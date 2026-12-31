// SPDX-License-Identifier: MPL-2.0
// TV-013: the music of the library as the Music screens show it: read off
// the main actor once the library is open, and again after another profile,
// a rescan or a play (the rows «Recently Played» and «Frequently Played»).
import Foundation
import PACore

@MainActor
final class MusicModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var albums: [MusicAlbumInfo] = []
    @Published private(set) var artists: [MusicArtistInfo] = []
    @Published private(set) var mixes: [MusicMixInfo] = []
    @Published private(set) var playlists: [MusicPlaylistInfo] = []
    @Published private(set) var recentlyPlayed: [MusicAlbumInfo] = []
    @Published private(set) var recentlyAdded: [MusicAlbumInfo] = []
    @Published private(set) var frequentlyPlayed: [MusicTrackInfo] = []
    private(set) var allTracks: [MusicTrackInfo] = []

    private(set) var library: MusicBrowsing?
    private var tracksByID: [String: MusicTrackInfo] = [:]
    private var albumsByKey: [String: MusicAlbumInfo] = [:]
    private var artistsByKey: [String: MusicArtistInfo] = [:]
    /// The last load started: an older one that ends later is dropped.
    private var loads = 0

    var isEmpty: Bool { allTracks.isEmpty }

    func load(_ library: MusicBrowsing?) async {
        guard let library else { return }
        self.library = library
        LibraryImageSource.shared.library = library
        await reload()
    }

    /// The library itself did not open: said here, too, instead of an endless
    /// wait (BUG-489).
    func unavailable(_ text: String) {
        guard library == nil else { return }
        phase = .failed(text)
    }

    /// Another profile: nothing of the one before stays (BUG-261).
    func clear() {
        loads += 1
        phase = .loading
        show(
            MusicLibrary(
                tracks: [], albums: [], artists: [], mixes: [],
                recentlyPlayed: [], recentlyAdded: [], frequentlyPlayed: []
            ), []
        )
    }

    func reload() async {
        guard let library else { return }
        loads += 1
        let load = loads
        let result = await Task.detached(priority: .userInitiated) {
            Result { try (library.musicLibrary(), library.musicPlaylists()) }
        }.value
        guard load == loads else { return }
        switch result {
        case let .success((music, playlists)):
            show(music, playlists)
            phase = .ready
        case let .failure(error):
            phase = .failed(PlayerModel.describe(error))
        }
    }

    private func show(_ music: MusicLibrary, _ playlists: [MusicPlaylistInfo]) {
        allTracks = music.tracks
        tracksByID = Dictionary(uniqueKeysWithValues: music.tracks.map { ($0.id, $0) })
        albumsByKey = Dictionary(uniqueKeysWithValues: music.albums.map { ($0.key, $0) })
        artistsByKey = Dictionary(uniqueKeysWithValues: music.artists.map { ($0.key, $0) })
        albums = music.albums
        artists = music.artists
        mixes = music.mixes
        self.playlists = playlists
        recentlyPlayed = albums(music.recentlyPlayed)
        recentlyAdded = albums(music.recentlyAdded)
        frequentlyPlayed = tracks(music.frequentlyPlayed)
    }

    func tracks(_ ids: [String]) -> [MusicTrackInfo] { ids.compactMap { tracksByID[$0] } }
    func albums(_ keys: [String]) -> [MusicAlbumInfo] { keys.compactMap { albumsByKey[$0] } }
    func album(_ key: String) -> MusicAlbumInfo? { albumsByKey[key] }
    func artist(_ key: String) -> MusicArtistInfo? { artistsByKey[key] }
    func mix(_ key: String) -> MusicMixInfo? { mixes.first { $0.key == key } }
    func playlist(_ id: Int64) -> MusicPlaylistInfo? { playlists.first { $0.id == id } }

    /// The artist of a name, as the core folds it.
    func artist(named name: String?) -> MusicArtistInfo? {
        guard let name else { return nil }
        return artistsByKey[name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()]
    }

    func playlistTracks(_ id: Int64) async -> [MusicTrackInfo] {
        guard let library else { return [] }
        let ids = await Task.detached { (try? library.playlistTracks(id: id)) ?? [] }.value
        return tracks(ids)
    }
}

extension MusicAlbumInfo: Identifiable {
    public var id: String { key }
    var displayTitle: String { title ?? String(localized: "Unknown album") }
    var displayArtist: String { artist ?? String(localized: "Unknown artist") }
}

extension MusicArtistInfo: Identifiable { public var id: String { key } }
extension MusicPlaylistInfo: Identifiable {}
extension MusicTrackInfo: Identifiable {}

extension MusicMixInfo: Identifiable {
    public var id: String { key }
    var displayTitle: String {
        genre.map { String(localized: "\($0) mix") } ?? String(localized: "From your favorites")
    }
}
