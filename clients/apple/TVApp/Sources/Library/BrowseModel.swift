// SPDX-License-Identifier: MPL-2.0
// TV-007: the library as the Home, Movies, TV Shows and Detail screens see
// it. Opens the core's database once, loads the rows off the main actor
// and keeps the last result, so switching tabs does not reload.
import Foundation
import SwiftUI

@MainActor
final class BrowseModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    /// Cards per Home row.
    static let rowLimit = 20

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var home = HomeContent()
    @Published private(set) var movies: [TVItem] = []
    @Published private(set) var shows: [TVItem] = []

    /// TV-020: «Dim Watched», «Watched at the End».
    let settings: ViewSettings

    /// The open library, nil until it is open.
    private(set) var library: LibraryBrowsing?
    private let open: @Sendable () throws -> LibraryBrowsing
    /// The library is open and its lists are not read yet, at every load:
    /// who watches is asked before anything of the last profile shows.
    var onOpened: ((ProfileService?) async -> Void)?
    /// Grows with every ``clear()``: what was read before it is dropped.
    private var clears = 0
    /// Loads that began, and the last of them that is on the screen: one that
    /// was overtaken does not put the old lists back.
    private var loads = 0
    private var shownLoad = 0

    /// PKG-013: the demo of this build, nil without clips in it.
    private let bundledDemo: DemoLibrary?
    /// The demo while it is shown. ``library`` stays the user's own: setup,
    /// profiles, notices and the Top Shelf never see the demo.
    @Published private(set) var demo: DemoLibrary?

    init(
        settings: ViewSettings? = nil,
        demo: DemoLibrary? = DemoLibrary.bundled,
        open: @escaping @Sendable () throws -> LibraryBrowsing = BrowseModel.defaultLibrary
    ) {
        self.settings = settings ?? ViewSettings()
        bundledDemo = demo
        self.open = open
    }

    /// Whether an empty Home offers the demo.
    var demoOffered: Bool { bundledDemo != nil && demo == nil }

    func startDemo() async {
        guard let bundledDemo, demo == nil, phase == .ready, home.isEmpty else { return }
        demo = bundledDemo
        await load()
    }

    func leaveDemo() async {
        guard demo != nil else { return }
        demo = nil
        await load()
    }

    /// What the lists, pages and the search read.
    private var shown: LibraryBrowsing? { demo ?? library }

    /// The library of this launch: the fixture for UI tests, otherwise the
    /// core's database (``StorageLayout/databaseURL``).
    nonisolated static func defaultLibrary() throws -> LibraryBrowsing {
        let args = ProcessInfo.processInfo.arguments
        if args.contains(FixtureLibrary.emptyLaunchArgument) { return FixtureLibrary(empty: true) }
        if args.contains(FixtureLibrary.launchArgument) {
            guard args.contains(FixtureProfiles.launchArgument) else { return FixtureLibrary() }
            let kid = args.contains(FixtureProfiles.kidActiveArgument)
            return FixtureLibrary(profiles: .household(kidActive: kid))
        }
        let layout = try StorageLayout.appContainer()
        _ = try layout.prepare()
        let path = layout.dataDirectory.appendingPathComponent(CoreLibrary.databaseFileName).path
        return try CoreLibrary(path: path)
    }

    /// `items` in the order of `shown`; new ones after them.
    nonisolated static func inPlace(_ items: [TVItem], as shown: [TVItem]) -> [TVItem] {
        guard !shown.isEmpty else { return items }
        let place = Dictionary(shown.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.enumerated().sorted {
            (place[$0.element.id] ?? shown.count + $0.offset) < (place[$1.element.id] ?? shown.count + $1.offset)
        }.map(\.element)
    }

    /// Opens the library (once) and loads every list. With `keepOrder` the
    /// walls do not move under the remote while titles are still found.
    func load(keepOrder: Bool = false) async {
        let open = self.open
        let existing = library
        let rows = Self.rowLimit
        let clears = self.clears
        loads += 1
        let mine = loads
        // The settings of the profile first: one of them is the order.
        let tried: Result<(LibraryBrowsing, [String: String?]), Error> =
            await Task.detached(priority: .userInitiated) {
                Result {
                    let lib = try existing ?? open()
                    return (lib, (try? lib.familySettings()) ?? [:])
                }
            }.value
        // One open library, also when two loads overlap at launch: the one
        // whose profiles were started, not a second one opened here.
        if library == nil, case let .success((lib, _)) = tried { library = lib }
        let first = library
        let opened = tried.map { (first ?? $0.0, $0.1) }
        if case let .success((lib, family)) = opened {
            if clears == self.clears { settings.apply(family: family) }
            await onOpened?(lib.profileService)
        }
        let watchedLast = settings.watchedLast
        let demo = self.demo
        let result: Result<(LibraryBrowsing, HomeContent, [TVItem], [TVItem], Bool), Error> =
            await Task.detached(priority: .userInitiated) {
                Result {
                    let lib = try opened.get().0
                    let home = try lib.home(rowLimit: rows)
                    // The demo ends by itself once the library has something.
                    if let demo, home.isEmpty {
                        return try (
                            lib, demo.home(rowLimit: rows),
                            demo.movies(watchedLast: watchedLast), demo.shows(watchedLast: watchedLast), true
                        )
                    }
                    return try (
                        lib, home,
                        lib.movies(watchedLast: watchedLast), lib.shows(watchedLast: watchedLast), false
                    )
                }
            }.value
        // The demo was opened or left meanwhile: its own load follows.
        guard demo === self.demo, mine > shownLoad else { return }
        switch result {
        case let .success((lib, home, movies, shows, isDemo)):
            library = lib
            guard clears == self.clears else { return }
            // The setting changed meanwhile: its own load brings the order.
            guard watchedLast == settings.watchedLast else { return }
            shownLoad = mine
            if !isDemo, self.demo != nil { self.demo = nil }
            self.home = home
            self.movies = keepOrder ? Self.inPlace(movies, as: self.movies) : movies
            self.shows = keepOrder ? Self.inPlace(shows, as: self.shows) : shows
            phase = .ready
        case let .failure(error):
            guard clears == self.clears else { return }
            phase = .failed(Self.describe(error))
        }
    }

    /// What a person reads. The words of the system name folders and codes:
    /// they go to the log only (BUG-489).
    nonisolated static func describe(_ error: Error) -> String {
        print("Library not read: \(error)")
        return String(localized: "Close Kinolune and open it again. If that does not help, restart the Apple TV.")
    }

    /// Another profile: nothing of the one before stays, also when its own
    /// lists cannot be read (BUG-261).
    func clear() {
        clears += 1
        home = HomeContent()
        movies = []
        shows = []
    }

    /// TV-020: the cards follow at once.
    func setDimWatched(_ on: Bool) async {
        await change(ViewSettings.dimWatchedKey, ViewSettings.text(dimWatched: on))
    }

    /// TV-020: the lists are read again in the new order.
    func setWatchedLast(_ on: Bool) async {
        await change(ViewSettings.watchedLastKey, ViewSettings.text(watchedLast: on))
        await load()
    }

    private func change(_ key: String, _ text: String?) async {
        settings.set(key, text)
        guard let library else { return }
        let sent = await Task.detached { (try? library.recordSetting(key, text)) ?? false }.value
        if sent { settings.markSeen(key, text) }
    }

    /// TV-011: the profiles of the open library (nil until it is open).
    var profileService: ProfileService? { library?.profileService }

    /// TV-009: the player's side of the open library (the fixture's
    /// simulated playback in UI tests).
    var playback: PlaybackLibrary? { demo ?? ownPlayback }

    /// The same of the user's library, also while the demo is shown.
    var ownPlayback: PlaybackLibrary? {
        if library is FixtureLibrary { return FixturePlayback.shared }
        return library as? PlaybackLibrary
    }

    /// TV-013: the music of the open library.
    var music: MusicBrowsing? {
        if let fixture = library as? FixtureLibrary {
            return fixture.empty ? nil : FixtureMusic.shared
        }
        return library as? MusicBrowsing
    }

    /// One item with its progress, nil if it is gone.
    /// The item, or nil when it is gone. A card the user just opened that
    /// is gone (removed by a rescan here or on another device) leaves the
    /// rows at once (BUG-100): the lists are read again.
    func item(id: String) async -> TVItem? {
        guard let library = shown else { return nil }
        let found = await Task.detached { try? library.item(id: id) }.value
        if found == nil { await load() }
        return found
    }

    /// The item as the lists have it, without asking the library.
    func known(_ id: String) -> TVItem? {
        let lists = [home.continueWatching, home.recentMovies, home.recentShows, home.favorites, movies, shows]
        for list in lists + home.playlists.map(\.items) {
            if let item = list.first(where: { $0.id == id }) { return item }
        }
        return nil
    }

    /// DSN-055: the pictures that light a page about `item`.
    func light(_ item: TVItem) -> LightArt? {
        LightArt(item, show: item.kind == .episode ? item.showID.flatMap(known) : nil)
    }

    func genres(id: String) async -> [String] {
        guard let library = shown else { return [] }
        return await Task.detached { (try? library.genres(id: id)) ?? [] }.value
    }

    /// TV-019: ratings and the age rating; nothing if they cannot be read.
    func facts(id: String) async -> ItemFacts {
        guard let library = shown else { return ItemFacts() }
        return await Task.detached { (try? library.facts(id: id)) ?? ItemFacts() }.value
    }

    /// TV-021: nothing while the library is closed or cannot be read.
    func search(_ text: String) async -> SearchResults {
        guard let library = shown else { return SearchResults() }
        return await Task.detached { (try? library.search(text, limit: 24)) ?? SearchResults() }.value
    }

    func seasons(showID: String) async -> [SeasonGroup] {
        guard let library = shown else { return [] }
        let episodes = await Task.detached { (try? library.episodes(showID: showID)) ?? [] }.value
        return SeasonGroup.group(episodes)
    }
}
