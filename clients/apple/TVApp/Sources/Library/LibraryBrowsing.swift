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

    /// "S1 · E3" for episodes, nil otherwise.
    var episodeLabel: String? {
        guard kind == .episode, let episode else { return nil }
        return "S\(season ?? 1) · E\(episode)"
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

/// The rows of Home.
struct HomeContent: Equatable, Sendable {
    var continueWatching: [TVItem] = []
    var recentMovies: [TVItem] = []
    var recentShows: [TVItem] = []

    var isEmpty: Bool { continueWatching.isEmpty && recentMovies.isEmpty && recentShows.isEmpty }

    /// Item of the hero at the top of Home: what the user watches now,
    /// otherwise the newest movie or show, with a backdrop if there is one.
    var hero: TVItem? {
        let candidates = continueWatching + recentMovies + recentShows
        return candidates.first { $0.backdropURL != nil } ?? candidates.first
    }
}

/// Read access to the library. Calls block on the database: run them off
/// the main actor.
protocol LibraryBrowsing: Sendable {
    func home(rowLimit: Int) throws -> HomeContent
    func movies() throws -> [TVItem]
    func shows() throws -> [TVItem]
    func episodes(showID: String) throws -> [TVItem]
    func item(id: String) throws -> TVItem?
    func genres(id: String) throws -> [String]
    /// TV-019: the ratings and the age rating of an item.
    func facts(id: String) throws -> ItemFacts
    /// TV-011: the profiles of this library; they filter every list above.
    var profileService: ProfileService? { get }
}

/// A season of a show and its episodes, in order.
struct SeasonGroup: Identifiable, Hashable, Sendable {
    /// 0 is Specials.
    var number: Int
    var episodes: [TVItem]
    var id: Int { number }
    var title: String { number == 0 ? "Specials" : "Season \(number)" }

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
}

// MARK: - The core's library

/// The library database of the core (`CoreLibraryBrowser`).
final class CoreLibrary: LibraryBrowsing, @unchecked Sendable {
    /// File name of the core's library database (the same on every platform).
    static let databaseFileName = "kinolune-core.db"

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
        let continuing = try browser.continueWatching(max: limit).map { entry in
            var item = TVItem(entry.item)
            let p = entry.progress
            if p.durationMs > 0, !entry.upNext {
                item.progress = min(1, max(0, Double(p.positionMs) / Double(p.durationMs)))
            }
            item.watched = p.watched
            item.upNext = entry.upNext
            return item
        }.map(withShowTitle)
        return try HomeContent(
            continueWatching: continuing,
            recentMovies: browser.recentlyAdded(kind: .movie, max: limit).map(TVItem.init),
            recentShows: browser.recentlyAdded(kind: .show, max: limit).map(TVItem.init)
        )
    }

    func movies() throws -> [TVItem] { try browser.movies().map(TVItem.init) }
    func shows() throws -> [TVItem] { try browser.shows().map(TVItem.init) }

    func episodes(showID: String) throws -> [TVItem] {
        try browser.episodes(showId: showID).map(TVItem.init)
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
        if let p = try browser.progress(id: id) {
            item.watched = p.watched
            if p.durationMs > 0, !p.watched, p.positionMs > 0 {
                item.progress = min(1, Double(p.positionMs) / Double(p.durationMs))
            }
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
