// SPDX-License-Identifier: MPL-2.0
// PKG-013: the demo library of an Apple TV without sources (App Store
// review, a first look): the clips of clients/flutter/app/assets/demo-clips,
// shared with the Flutter apps. The video is made by tools/demo/clips.py
// before a store build; without it there is no demo and no button for it.
// Nothing of the demo is saved, synced or put on the Top Shelf: the library
// of the user stays open beside it (BrowseModel.startDemo).
import Foundation
import PACore

final class DemoLibrary: LibraryBrowsing, PlaybackLibrary, @unchecked Sendable {
    /// Launch argument of UI tests: a made-up clip on the simulated engine.
    static let fixtureArgument = "-fixture-demo-clip"

    /// A clip of clips.json with where it plays from.
    struct Clip: Sendable {
        var id: String
        var title: String
        var year: Int
        var seconds: Int
        var overview: String
        var attribution: String
        var genres: [String]
        var poster: URL?
        var backdrop: URL?
        var uri: String
    }

    /// The list as it is written in clips.json.
    private struct List: Decodable {
        struct Entry: Decodable {
            var id: String
            var file: String
            var title: String
            var year: Int
            var seconds: Int
            var overview: String
            var attribution: String
            var genres: [String]
            var poster: String
            var backdrop: String
        }

        var clips: [Entry]
    }

    /// The demo of this build, nil without clips.
    static let bundled: DemoLibrary? = {
        if ProcessInfo.processInfo.arguments.contains(fixtureArgument) {
            return DemoLibrary(clips: [Clip(
                id: "demo-fixture", title: "Sample Clip", year: 2020, seconds: 600,
                overview: "A clip that stands in for the demo.", attribution: "(c) Someone, CC BY 4.0",
                genres: ["Short"], uri: FixturePlayback.simulatedURI + "?ms=600000"
            )])
        }
        guard let resources = Bundle.main.resourceURL else { return nil }
        return DemoLibrary(folder: resources.appendingPathComponent("demo-clips", isDirectory: true), pictures: resources)
    }()

    private let clips: [Clip]
    private let lock = NSLock()
    /// Position and «watched» of this run, by clip.
    private var played: [String: (positionMs: UInt64, watched: Bool)] = [:]

    init?(clips: [Clip]) {
        guard !clips.isEmpty else { return nil }
        self.clips = clips
    }

    /// The clips of clips.json whose video is in `folder`.
    convenience init?(folder: URL, pictures: URL) {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("clips.json")),
              let list = try? JSONDecoder().decode(List.self, from: data)
        else { return nil }
        let there = { (url: URL) -> URL? in FileManager.default.fileExists(atPath: url.path) ? url : nil }
        self.init(clips: list.clips.compactMap { entry in
            guard let video = there(folder.appendingPathComponent(entry.file)) else { return nil }
            return Clip(
                id: entry.id, title: entry.title, year: entry.year, seconds: entry.seconds,
                overview: entry.overview, attribution: entry.attribution, genres: entry.genres,
                poster: there(pictures.appendingPathComponent(entry.poster)),
                backdrop: there(pictures.appendingPathComponent(entry.backdrop)),
                uri: video.absoluteString
            )
        })
    }

    private func shown(_ clip: Clip) -> TVItem {
        var item = TVItem(
            id: clip.id, kind: .movie, title: clip.title, year: clip.year,
            overview: "\(clip.overview)\n\(clip.attribution)",
            durationMs: Int64(clip.seconds) * 1000,
            posterURL: clip.poster, backdropURL: clip.backdrop
        )
        if let state = lock.withLock({ played[clip.id] }) {
            item.watched = state.watched
            if !state.watched, state.positionMs > 0 {
                item.progress = min(1, Double(state.positionMs) / Double(clip.seconds * 1000))
            }
        }
        return item
    }

    // MARK: Lists

    func home(rowLimit: Int) throws -> HomeContent {
        HomeContent(recentMovies: Array(clips.prefix(rowLimit)).map(shown))
    }

    func movies(watchedLast _: Bool) throws -> [TVItem] { clips.map(shown) }
    func shows(watchedLast _: Bool) throws -> [TVItem] { [] }
    func episodes(showID _: String) throws -> [TVItem] { [] }
    func item(id: String) throws -> TVItem? { clips.first { $0.id == id }.map(shown) }
    func genres(id: String) throws -> [String] { clips.first { $0.id == id }?.genres ?? [] }
    func facts(id _: String) throws -> ItemFacts { ItemFacts() }

    func search(_ text: String, limit: Int) throws -> SearchResults {
        let found = clips.filter { $0.title.localizedCaseInsensitiveContains(text) }
        return SearchResults(movies: Array(found.prefix(limit)).map(shown))
    }

    func familySettings() throws -> [String: String?] { [:] }
    func recordSetting(_: String, _: String?) throws -> Bool { false }
    var profileService: ProfileService? { nil }

    // MARK: Player

    func playTarget(itemID: String) throws -> PlayTarget {
        guard let clip = clips.first(where: { $0.id == itemID }) else {
            throw LibraryBrowseError.Invalid(details: "no clip \(itemID)")
        }
        let state = lock.withLock { played[clip.id] }
        return PlayTarget(
            itemId: clip.id, kind: .movie, title: clip.title, showTitle: nil, posterUrl: nil,
            season: nil, episode: nil, uris: [clip.uri],
            // tools/demo/clips.py makes H.264 in MP4; the core picks the engine.
            media: clip.uri.hasSuffix(".mp4")
                ? AppleMediaFacts(container: "mov,mp4,m4a,3gp,3g2,mj2", videoCodec: "h264", source: .local)
                : AppleMediaFacts(),
            startPositionMs: state.map { $0.watched ? 0 : $0.positionMs } ?? 0,
            durationMs: UInt64(clip.seconds) * 1000,
            sourceId: 0, relPath: clip.id, sourceName: String(localized: "Demo"),
            passwordMissing: false, subtitles: [], skipSegments: [], next: nil
        )
    }

    func checkPlay(_: PlayTarget) -> PlayCheck { .ready }

    func saveProgress(itemID: String, positionMs: UInt64, durationMs _: UInt64, watched: Bool) throws {
        lock.withLock { played[itemID] = (positionMs, watched) }
    }

    func setSourcePassword(sourceID _: Int64, password _: String) throws {}
    func previews(for _: PlayTarget) -> SeekPreviews? { nil }
    func sources() throws -> [LibrarySource] { [] }
    func checkSource(id _: Int64) -> PlayCheck { .ready }
}
