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

    /// The open library, nil until it is open.
    private(set) var library: LibraryBrowsing?
    private let open: @Sendable () throws -> LibraryBrowsing

    init(open: @escaping @Sendable () throws -> LibraryBrowsing = BrowseModel.defaultLibrary) {
        self.open = open
    }

    /// The library of this launch: the fixture for UI tests, otherwise the
    /// core's database in Application Support (`<container>/Library/
    /// Application Support/Kinolune/kinolune-core.db`, where the core keeps
    /// it on iOS and tvOS).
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

    /// Opens the library (once) and loads every list.
    func load() async {
        let open = self.open
        let existing = library
        let rows = Self.rowLimit
        let result: Result<(LibraryBrowsing, HomeContent, [TVItem], [TVItem]), Error> =
            await Task.detached(priority: .userInitiated) {
                Result {
                    let lib = try existing ?? open()
                    return try (lib, lib.home(rowLimit: rows), lib.movies(), lib.shows())
                }
            }.value
        switch result {
        case let .success((lib, home, movies, shows)):
            library = lib
            self.home = home
            self.movies = movies
            self.shows = shows
            phase = .ready
        case let .failure(error):
            phase = .failed(String(describing: error))
        }
    }

    /// TV-011: the profiles of the open library (nil until it is open).
    var profileService: ProfileService? { library?.profileService }

    /// TV-009: the player's side of the open library (the fixture's
    /// simulated playback in UI tests).
    var playback: PlaybackLibrary? {
        if library is FixtureLibrary { return FixturePlayback.shared }
        return library as? PlaybackLibrary
    }

    /// One item with its progress, nil if it is gone.
    /// The item, or nil when it is gone. A card the user just opened that
    /// is gone (removed by a rescan here or on another device) leaves the
    /// rows at once (BUG-100): the lists are read again.
    func item(id: String) async -> TVItem? {
        guard let library else { return nil }
        let found = await Task.detached { try? library.item(id: id) }.value
        if found == nil { await load() }
        return found
    }

    func genres(id: String) async -> [String] {
        guard let library else { return [] }
        return await Task.detached { (try? library.genres(id: id)) ?? [] }.value
    }

    /// TV-019: ratings and the age rating; nothing if they cannot be read.
    func facts(id: String) async -> ItemFacts {
        guard let library else { return ItemFacts() }
        return await Task.detached { (try? library.facts(id: id)) ?? ItemFacts() }.value
    }

    func seasons(showID: String) async -> [SeasonGroup] {
        guard let library else { return [] }
        let episodes = await Task.detached { (try? library.episodes(showID: showID)) ?? [] }.value
        return SeasonGroup.group(episodes)
    }
}
