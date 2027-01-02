// SPDX-License-Identifier: MPL-2.0
// TV-007: what the Home, grid and Detail screens read from the library.
//
// The real library is the core's database (`kinolune-core.db`, LIB-001),
// read through `CoreLibraryBrowser` of PACore. UI tests and previews use
// ``FixtureLibrary`` instead (launch argument `-fixture-library`), so they
// do not depend on a scanned library.
import Foundation
import PACore

/// A movie, show or episode as the TV screens show it.
struct TVItem: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case movie
        case show
        case episode
        case track
    }

    var id: String
    var kind: Kind
    var title: String
    var originalTitle: String?
    var year: Int?
    var overview: String?
    /// Episodes: the show item and its title.
    var showID: String?
    var showTitle: String?
    var season: Int?
    var episode: Int?
    var durationMs: Int64?
    var posterURL: URL?
    var backdropURL: URL?
    /// Watched part, 0…1, when the item is in progress.
    var progress: Double?
    var watched = false
    /// Continue Watching: the next episode after a finished one.
    var upNext = false
    /// When its file was found (TV-010: the order of «New» in the Top Shelf).
    var addedAt: Date?
    /// When it was last played here or on another device (the episode a
    /// show goes on with, BUG-133).
    var playedAtMs: Int64?

    /// "S1 · E3" for episodes, nil otherwise.
    var episodeLabel: String? {
        guard kind == .episode, let episode else { return nil }
        return String(localized: "S\(Int(season ?? 1)) · E\(Int(episode))")
    }

    /// Title of a card: the show's for an episode ("Show"), else the item's.
    var cardTitle: String { kind == .episode ? (showTitle ?? title) : title }

    /// Line under a card: "S1 · E3 · Episode title" for episodes, the year
    /// otherwise.
    var cardSubtitle: String? {
        if let label = episodeLabel {
            return showTitle == nil ? label : "\(label) · \(title)"
        }
        return year.map(String.init)
    }

    /// Runtime in minutes, nil if unknown.
    var minutes: Int? {
        guard let durationMs, durationMs > 0 else { return nil }
        return Int((durationMs + 30000) / 60000)
    }
}

/// A playlist of videos (TV-023): a shelf of Home under its name.
struct TVPlaylist: Identifiable, Equatable, Sendable {
    var id: Int64
    var name: String
    var items: [TVItem]

    /// The shelf's id, in the focus and in the tests.
    var row: String { "row-playlist-\(id)" }
}

/// The rows of Home.
struct HomeContent: Equatable, Sendable {
    var continueWatching: [TVItem] = []
    var recentMovies: [TVItem] = []
    var recentShows: [TVItem] = []
    /// Below the rows; never the first thing on the page.
    var playlists: [TVPlaylist] = []
    /// TV-024: movies and shows, the last added first; below what is new.
    var favorites: [TVItem] = []

    var isEmpty: Bool { continueWatching.isEmpty && recentMovies.isEmpty && recentShows.isEmpty }

    /// The first row of Home: what is being watched, else what is new.
    var lead: [TVItem] { rows.first.map(items) ?? [] }

    enum Row: String {
        case continueWatching = "row-continue"
        case movies = "row-recent-movies"
        case shows = "row-recent-shows"
        case favorites = "row-favorites"
    }

    /// The rows that have something, from the top.
    var rows: [Row] { [Row.continueWatching, .movies, .shows, .favorites].filter { !items($0).isEmpty } }

    func items(_ row: Row) -> [TVItem] {
        switch row {
        case .continueWatching: continueWatching
        case .movies: recentMovies
        case .shows: recentShows
        case .favorites: favorites
        }
    }
}

extension [TVItem] {
    /// `item` as this list has it now (BUG-261: a card that keeps the focus
    /// keeps the value it had then); nil when it is gone.
    func current(_ item: TVItem?) -> TVItem? {
        guard let item else { return nil }
        return first { $0.id == item.id }
    }
}

/// Read access to the library. Calls block on the database: run them off
/// the main actor.
protocol LibraryBrowsing: Sendable {
    func home(rowLimit: Int) throws -> HomeContent
    /// By title; with `watchedLast` the fully watched titles after the rest
    /// (TV-020, the core sorts).
    func movies(watchedLast: Bool) throws -> [TVItem]
    func shows(watchedLast: Bool) throws -> [TVItem]
    func episodes(showID: String) throws -> [TVItem]
    /// TV-014: the movies and episodes added last.
    func newest(limit: Int) throws -> [NewTitle]
    func item(id: String) throws -> TVItem?
    func genres(id: String) throws -> [String]
    /// TV-019: the ratings and the age rating of an item.
    func facts(id: String) throws -> ItemFacts
    /// TV-021: movies, shows and episodes matching `text`.
    func search(_ text: String, limit: Int) throws -> SearchResults
    /// TV-020: the family's values of the interface settings of the active
    /// profile, by preference key (SYNC-021); nil is the default.
    func familySettings() throws -> [String: String?]
    /// Sends a change to the profile's other devices; false without a family.
    func recordSetting(_ key: String, _ text: String?) throws -> Bool
    /// TV-011: the profiles of this library; they filter every list above.
    var profileService: ProfileService? { get }
    /// TV-024: what the menu of a title does; nil: nothing can be changed.
    var actions: LibraryActing? { get }
    /// LIB-030: the last repair of the library file the user was not told
    /// of yet; once.
    func takeRepair() -> LibraryRepairNotice?
    /// LIB-030: moves the write-ahead log into the file before tvOS
    /// suspends the app (it may end it without a word).
    func checkpoint()
}

/// LIB-030: the library file was damaged and mended itself.
struct LibraryRepairNotice: Equatable, Sendable {
    /// When the copy it rolled back to was made; nil: rebuilt in place.
    let restoredFrom: Date?
    /// Some marks or progress may be gone (no intact copy had them).
    let userDataLost: Bool
}

extension LibraryBrowsing {
    var actions: LibraryActing? { nil }
    func newest(limit _: Int) throws -> [NewTitle] { [] }
    func takeRepair() -> LibraryRepairNotice? { nil }
    func checkpoint() {}
    /// By title, whatever the setting (what does not depend on the order).
    func movies() throws -> [TVItem] { try movies(watchedLast: false) }
    func shows() throws -> [TVItem] { try shows(watchedLast: false) }
}

/// TV-021: what a search found, each list best first.
struct SearchResults: Equatable, Sendable {
    var movies: [TVItem] = []
    var shows: [TVItem] = []
    var episodes: [TVItem] = []
    var isEmpty: Bool { movies.isEmpty && shows.isEmpty && episodes.isEmpty }
}

/// A season of a show and its episodes, in order.
struct SeasonGroup: Identifiable, Hashable, Sendable {
    /// 0 is Specials.
    var number: Int
    var episodes: [TVItem]
    var id: Int { number }
    var title: String { number == 0 ? String(localized: "Specials") : String(localized: "Season \(Int(number))") }

    /// Episodes grouped by season: regular seasons in order, Specials (0)
    /// last; an episode without a season number counts as season 1.
    static func group(_ episodes: [TVItem]) -> [SeasonGroup] {
        let bySeason = Dictionary(grouping: episodes) { $0.season ?? 1 }
        let numbers = bySeason.keys.sorted { a, b in
            if a == 0 { return false }
            if b == 0 { return true }
            return a < b
        }
        return numbers.map { n in
            SeasonGroup(
                number: n,
                episodes: (bySeason[n] ?? []).sorted { ($0.episode ?? Int.max) < ($1.episode ?? Int.max) }
            )
        }
    }

    /// BUG-133: the episode a show goes on with, the rule of the phone app
    /// (`showContinueTarget`). The last played one decides: not finished —
    /// that one; finished — the next regular episode; nothing played, or
    /// everything finished — the first regular episode.
    /// Of episodes marked together the last one decides, and of episodes
    /// marked unwatched together the first (BUG-439).
    static func next(in seasons: [SeasonGroup]) -> TVItem? {
        let regular = seasons.filter { $0.number != 0 }.flatMap(\.episodes)
        let all = seasons.flatMap(\.episodes)
        let first = regular.first ?? all.first
        guard let latest = all.compactMap(\.playedAtMs).max() else { return first }
        let together = all.filter { $0.playedAtMs == latest }
        guard let last = together.last(where: { $0.watched || ($0.progress ?? 0) > 0 }) ?? together.first
        else { return first }
        let finished = last.watched || (last.progress ?? 0) > 0.95
        if !finished { return last }
        guard let at = regular.firstIndex(where: { $0.id == last.id }) else { return first }
        return regular.indices.contains(at + 1) ? regular[at + 1] : first
    }
}

// MARK: - The core's library

/// The library database of the core (`CoreLibraryBrowser`).
final class CoreLibrary: LibraryBrowsing, @unchecked Sendable {
    /// File name of the core's library database (the same on every platform).
    static let databaseFileName = "kinolune-core.db"
    /// Playlists on Home: the ones changed last.
    static let playlistLimit: UInt32 = 8

    /// Also the profiles of the library (ProfileService.swift, TV-011).
    let browser: CoreLibraryBrowser

    init(path: String) throws {
        browser = try CoreLibraryBrowser.open(path: path)
        // TV-009: network sources (SMB, WebDAV, …) through the source
        // manager, with the passwords of the Keychain (CoreSecrets.open at
        // launch). Local folders play without it.
        do {
            try browser.connectSources()
        } catch {
            print("Sources not connected: \(error)")
        }
    }

    func home(rowLimit: Int) throws -> HomeContent {
        let limit = UInt32(clamping: rowLimit)
        let hidden = try ContinueHidden(profile: browser.activeProfile().id)
        let continuing = try browser.continueWatching(max: limit).map { entry in
            var item = TVItem(entry.item)
            let p = entry.progress
            if p.durationMs > 0, !entry.upNext {
                item.progress = min(1, max(0, Double(p.positionMs) / Double(p.durationMs)))
            }
            // The progress of an Up Next entry is that of the episode before.
            item.watched = p.watched && !entry.upNext
            item.upNext = entry.upNext
            item.playedAtMs = p.updatedAtMs
            return item
        }.filter { !hidden.hides($0) }.map(withShowTitle)
        return try HomeContent(
            continueWatching: continuing,
            recentMovies: marked(browser.recentlyAdded(kind: .movie, max: limit), .movie),
            recentShows: marked(browser.recentlyAdded(kind: .show, max: limit), .show),
            playlists: playlists(rowLimit: limit),
            favorites: favorites()
        )
    }

    private func favorites() throws -> [TVItem] {
        let found = try browser.favorites()
        guard !found.isEmpty else { return [] }
        let watched = try Set(browser.watchedTitles(kind: .movie) + browser.watchedTitles(kind: .show))
        return found.map {
            var item = TVItem($0)
            item.watched = watched.contains(item.id)
            return item
        }
    }

    /// TV-023: the shelves under the rows. Posters stand there, so an
    /// episode has the one of its show.
    private func playlists(rowLimit: UInt32) throws -> [TVPlaylist] {
        try browser.videoPlaylists(maxLists: Self.playlistLimit, maxItems: rowLimit).map { list in
            try TVPlaylist(id: list.id, name: list.name, items: list.items.map {
                var item = try withShowTitle(TVItem($0))
                if let p = try browser.progress(id: item.id) { item.apply(p) }
                if let showID = item.showID, let show = try browser.item(id: showID) {
                    item.posterURL = TVItem.imageURL(show.posterUrl) ?? item.posterURL
                }
                return item
            })
        }
    }

    func newest(limit: Int) throws -> [NewTitle] {
        try (browser.recentlyAdded(kind: .movie, max: UInt32(limit)) + browser.recentlyAdded(kind: .episode, max: UInt32(limit)))
            .map { try NewTitle(item: withShowTitle(TVItem($0)), addedAtMs: $0.addedAtMs ?? 0) }
    }

    func movies(watchedLast: Bool) throws -> [TVItem] {
        try marked(browser.titles(kind: .movie, watchedLast: watchedLast), .movie)
    }

    func shows(watchedLast: Bool) throws -> [TVItem] {
        try marked(browser.titles(kind: .show, watchedLast: watchedLast), .show)
    }

    /// Titles with their watched state (TV-020).
    private func marked(_ items: [LibraryItem], _ kind: LibraryItemKind) throws -> [TVItem] {
        guard !items.isEmpty else { return [] }
        let watched = try Set(browser.watchedTitles(kind: kind))
        return items.map {
            var item = TVItem($0)
            item.watched = watched.contains(item.id)
            return item
        }
    }

    func episodes(showID: String) throws -> [TVItem] {
        let progress = try browser.episodeProgress(showId: showID)
        return try browser.episodes(showId: showID).map {
            var item = TVItem($0)
            if let p = progress[item.id] { item.apply(p) }
            return item
        }
    }

    func search(_ text: String, limit: Int) throws -> SearchResults {
        let found = try browser.search(text: text, perGroup: UInt32(clamping: limit))
        return try SearchResults(
            movies: marked(found.movies, .movie),
            shows: marked(found.shows, .show),
            episodes: found.episodes.map(TVItem.init).map(withShowTitle)
        )
    }

    func familySettings() throws -> [String: String?] { try browser.uiSettings() }

    func recordSetting(_ key: String, _ text: String?) throws -> Bool {
        try browser.recordUiSetting(key: key, value: text)
    }

    /// An episode with the title of its show (the core's item has only the
    /// episode's own title).
    private func withShowTitle(_ item: TVItem) throws -> TVItem {
        guard item.kind == .episode, let showID = item.showID else { return item }
        var out = item
        out.showTitle = try browser.item(id: showID)?.title
        return out
    }

    func item(id: String) throws -> TVItem? {
        guard var item = try browser.item(id: id).map(TVItem.init).map(withShowTitle) else { return nil }
        if item.kind == .show {
            item.watched = try browser.watchedTitles(kind: .show).contains(id)
        } else if let p = try browser.progress(id: id) {
            item.apply(p)
        }
        return item
    }

    func genres(id: String) throws -> [String] { try browser.genres(id: id) }

    func facts(id: String) throws -> ItemFacts {
        let region = Locale.current.region?.identifier ?? ""
        return try ItemFacts(
            ratings: browser.ratings(id: id).map {
                TVRating(provider: $0.provider, value: $0.value, votes: $0.votes.map { Int($0) })
            },
            age: browser.ageRating(id: id, region: region).flatMap { ItemFacts.ageBadge($0.label) }
        )
    }

    var profileService: ProfileService? { self }
    var actions: LibraryActing? { self }

    func takeRepair() -> LibraryRepairNotice? {
        browser.takeRepair().map {
            LibraryRepairNotice(
                restoredFrom: $0.restoredFromMs.map { Date(timeIntervalSince1970: Double($0) / 1000) },
                userDataLost: $0.userDataLost
            )
        }
    }

    func checkpoint() { _ = try? browser.checkpoint() }
}

extension TVItem {
    init(_ item: LibraryItem) {
        let kind: Kind = switch item.kind {
        case .movie: .movie
        case .show: .show
        case .episode: .episode
        case .track: .track
        }
        self.init(
            id: item.id,
            kind: kind,
            title: item.title,
            originalTitle: item.originalTitle,
            year: item.year.map { Int($0) },
            overview: item.overview,
            showID: item.showId,
            season: item.season.map { Int($0) },
            episode: item.episode.map { Int($0) },
            durationMs: item.durationMs,
            posterURL: TVItem.imageURL(item.posterUrl),
            backdropURL: TVItem.imageURL(item.backdropUrl)
        )
        addedAt = Date(ms: item.addedAtMs)
    }

    /// The watched state, and the watched part of a started item.
    mutating func apply(_ p: LibraryProgress) {
        watched = p.watched
        playedAtMs = p.updatedAtMs
        if p.durationMs > 0, !p.watched, p.positionMs > 0 {
            progress = min(1, Double(p.positionMs) / Double(p.durationMs))
        }
    }

    /// Only http(s) images are shown: `file://` art of a Mac's local
    /// folder does not exist on the Apple TV.
    static func imageURL(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http"
        else { return nil }
        return url
    }
}
