// SPDX-License-Identifier: MPL-2.0
// TV-013: the made-up music of the fixture library (`-fixture-library`):
// neutral names, drawn covers, synced lyrics on the first album. With the
// environment variable `PA_MUSIC_CLIPS` (a folder of audio files, played in
// the order of their names) the tracks of the first album really sound.
import Foundation
import PACore
import UIKit

final class FixtureMusic: MusicBrowsing, @unchecked Sendable {
    static let clipsEnvironment = "PA_MUSIC_CLIPS"
    /// Launch argument: the tracks last a few seconds (ends and joins come
    /// quickly in UI tests).
    static let shortArgument = "-fixture-music-short"
    static let shared = FixtureMusic()

    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains(FixtureLibrary.launchArgument)
    }

    static let clips: [String] = {
        guard let folder = ProcessInfo.processInfo.environment[clipsEnvironment], !folder.isEmpty else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map { folder + "/" + $0 }
    }()

    struct Album {
        var title: String
        var artist: String
        var year: Int64
        var tracks: [String]
        var hue: Double
        var cover = true
    }

    static let albumList: [Album] = [
        Album(title: "Quiet Rooms", artist: "Sample Artist", year: 2021,
              tracks: ["First Light", "Long Way Round", "Paper Windows", "Low Tide", "Second Floor", "Night Bus"], hue: 0.08),
        Album(title: "Glass Garden", artist: "Sample Artist", year: 2018,
              tracks: ["Overture", "Green Hours", "Slow Rain", "Afterglow"], hue: 0.38),
        Album(title: "Harbor Songs", artist: "The Placeholder Band", year: 2015,
              tracks: ["Anchor", "Salt and Wire", "Lighthouse", "Ebb", "Return"], hue: 0.56),
        Album(title: "Northern Static", artist: "Example Trio", year: 2023,
              tracks: ["Signal", "Carrier", "Noise Floor"], hue: 0.72),
        Album(title: "Demo Tapes", artist: "Example Trio", year: 2009,
              tracks: ["Take One", "Take Two"], hue: 0.95, cover: false),
        Album(title: "A Record with a Title That Is Much Too Long for One Line of a Card", artist: "Test Orchestra",
              year: 1998, tracks: ["Movement I", "Movement II", "Movement III"], hue: 0.14),
    ]

    private let library: MusicLibrary
    private let lock = NSLock()
    private var plays: [String] = []
    /// Track ids in the order they were played.
    var recorded: [String] { lock.withLock { plays } }

    init(short: Bool = ProcessInfo.processInfo.arguments.contains(FixtureMusic.shortArgument)) {
        var tracks: [MusicTrackInfo] = []
        var albums: [MusicAlbumInfo] = []
        for (a, album) in Self.albumList.enumerated() {
            let key = "album-\(a + 1)"
            let art = album.cover ? "pa-art://1/\(a).png" : nil
            let list = album.tracks.enumerated().map { n, title in
                MusicTrackInfo(
                    id: "t\((a + 1) * 100 + n + 1)", title: title, artist: album.artist, album: album.title,
                    albumKey: key, disc: 1, number: Int64(n + 1),
                    durationMs: short ? 10000 : Int64(150 + 17 * n) * 1000, format: "FLAC 24/96", artwork: art
                )
            }
            tracks += list
            albums.append(MusicAlbumInfo(
                key: key, title: album.title, artist: album.artist, year: album.year, artwork: art,
                trackIds: list.map(\.id), multiDisc: false,
                durationMs: list.compactMap(\.durationMs).reduce(0, +), format: "FLAC 24/96"
            ))
        }
        let names = Set(Self.albumList.map(\.artist)).sorted()
        let artists = names.map { name in
            let own = albums.filter { $0.artist == name }
            return MusicArtistInfo(
                key: name.lowercased(), name: name, artwork: own.first { $0.artwork != nil }?.artwork,
                albumKeys: own.map(\.key),
                appearsOnKeys: name == "Example Trio" ? ["album-3"] : [],
                trackIds: own.flatMap(\.trackIds)
            )
        }
        library = MusicLibrary(
            tracks: tracks, albums: albums.sorted { ($0.title ?? "") < ($1.title ?? "") }, artists: artists,
            mixes: [
                MusicMixInfo(key: "favorites", genre: nil, artwork: albums[1].artwork, trackIds: ["t201", "t101", "t302"]),
                MusicMixInfo(key: "genre:ambient", genre: "Ambient", artwork: albums[2].artwork,
                             trackIds: ["t301", "t103", "t401", "t204"]),
            ],
            recentlyPlayed: ["album-1", "album-3"],
            recentlyAdded: ["album-4", "album-1", "album-2", "album-6", "album-5", "album-3"],
            frequentlyPlayed: ["t102", "t303", "t101", "t401", "t202", "t105"]
        )
    }

    func musicLibrary() throws -> MusicLibrary { library }

    func musicPlaylists() throws -> [MusicPlaylistInfo] {
        [
            MusicPlaylistInfo(id: 1, name: "Evening", trackCount: 5, server: nil),
            MusicPlaylistInfo(id: 2, name: "Road Trip", trackCount: 3, server: "Fixture NAS"),
        ]
    }

    func playlistTracks(id: Int64) throws -> [String] {
        id == 1 ? ["t103", "t201", "t302", "t401", "t104"] : ["t301", "t102", "t601"]
    }

    func streams(trackIDs: [String]) throws -> [MusicStream] {
        let lengths = Dictionary(uniqueKeysWithValues: library.tracks.map { ($0.id, $0.durationMs ?? 0) })
        return trackIDs.compactMap { id in
            guard let length = lengths[id] else { return nil }
            let number = Int(id.dropFirst()) ?? 0
            if number / 100 == 1, Self.clips.indices.contains(number % 100 - 1) {
                return MusicStream(trackId: id, uri: Self.clips[number % 100 - 1])
            }
            return MusicStream(trackId: id, uri: "fixture://track?ms=\(length)")
        }
    }

    func checkTrack(id _: String) -> PlayCheck { .ready }
    func recordPlay(trackID: String) throws { lock.withLock { plays.append(trackID) } }
    func setSourcePassword(sourceID _: Int64, password _: String) throws {}

    /// The first album has synced lyrics, the second plain ones.
    func lyrics(trackID: String, online _: Bool) throws -> MusicLyrics? {
        switch trackID.prefix(2) {
        case "t1":
            let words = [
                "This is the first made-up line", "It stands where a song would be", "",
                "A longer line that does not fit the column and has to go on below",
                "Every few seconds comes the next one", "Nothing here was ever sung",
            ]
            return MusicLyrics(
                lines: (0 ..< 48).map { MusicLyricLine(timeMs: UInt32(1000 + $0 * 3000), text: words[$0 % words.count]) },
                plain: nil
            )
        case "t2":
            let verse = "These lyrics have no times\nThey are only text\nOne line after another\n"
            return MusicLyrics(lines: [], plain: Array(repeating: verse, count: 6).joined(separator: "\n"))
        default:
            return nil
        }
    }

    /// A drawn cover: two colours and a few circles.
    func artwork(_ reference: String) throws -> Data {
        let index = Int(reference.dropFirst("pa-art://1/".count).prefix { $0.isNumber }) ?? 0
        let hue = Self.albumList[index % Self.albumList.count].hue
        let side = 600.0
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).pngData { context in
            let colors = [
                UIColor(hue: hue, saturation: 0.55, brightness: 0.75, alpha: 1).cgColor,
                UIColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.25, alpha: 1).cgColor,
            ]
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            for ring in 0 ..< 5 {
                UIColor.white.withAlphaComponent(0.10 + 0.04 * Double(ring)).setStroke()
                let inset = 60 + Double(ring) * 45 + Double(index) * 8
                let path = UIBezierPath(ovalIn: CGRect(x: inset, y: inset * 0.8, width: side - 2 * inset, height: side - 2 * inset))
                path.lineWidth = 6
                path.stroke()
            }
        }
    }
}
