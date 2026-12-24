// SPDX-License-Identifier: MPL-2.0
// TV-013: what the Music section asks the library. The core groups the
// tracks, picks the lyrics and serves the files (pa-ffi music.rs); UI tests
// use ``FixtureMusic``.
import Foundation
import ImageIO
import PACore
import UniformTypeIdentifiers

/// The music side of the library. Calls may block on the network: run them
/// off the main actor.
protocol MusicBrowsing: Sendable {
    func musicLibrary() throws -> MusicLibrary
    func musicPlaylists() throws -> [MusicPlaylistInfo]
    func playlistTracks(id: Int64) throws -> [String]
    func streams(trackIDs: [String]) throws -> [MusicStream]
    /// Opens the file once, as the player will.
    func checkTrack(id: String) -> PlayCheck
    func recordPlay(trackID: String) throws
    /// nil: there are none. `online` allows LRCLIB.
    func lyrics(trackID: String, online: Bool) throws -> MusicLyrics?
    func setSourcePassword(sourceID: Int64, password: String) throws
    /// The picture behind a `pa-art://` reference.
    func artwork(_ reference: String) throws -> Data
}

extension CoreLibrary: MusicBrowsing {
    func musicLibrary() throws -> MusicLibrary { try browser.musicLibrary() }
    func musicPlaylists() throws -> [MusicPlaylistInfo] { try browser.musicPlaylists() }
    func playlistTracks(id: Int64) throws -> [String] { try browser.musicPlaylistTracks(id: id) }
    func streams(trackIDs: [String]) throws -> [MusicStream] { try browser.musicStreams(trackIds: trackIDs) }
    func checkTrack(id: String) -> PlayCheck { browser.checkTrack(trackId: id) }
    func recordPlay(trackID: String) throws { _ = try browser.recordTrackPlay(trackId: trackID) }
    func lyrics(trackID: String, online: Bool) throws -> MusicLyrics? {
        try browser.trackLyrics(trackId: trackID, online: online)
    }

    func artwork(_ reference: String) throws -> Data { Data(try browser.artwork(reference: reference)) }
}

// MARK: - Covers

/// Covers of the core as URLs for ``CachedImage``: `pa-art:<reference>`.
enum MusicArtwork {
    static let scheme = "pa-art"
    /// Longest side of a cached cover: what Now Playing shows.
    static let maxPixels = 1200

    static func url(_ reference: String?) -> URL? {
        guard let reference else { return nil }
        guard reference.hasPrefix(scheme + "://") else { return TVItem.imageURL(reference) }
        // The path of a file may hold anything: one opaque, encoded part.
        return reference.addingPercentEncoding(withAllowedCharacters: .alphanumerics)
            .flatMap { URL(string: scheme + ":" + $0) }
    }

    static func reference(_ url: String) -> String? {
        guard url.hasPrefix(scheme + ":") else { return nil }
        return url.dropFirst(scheme.count + 1).removingPercentEncoding
    }

    /// Scans of covers come in thousands of pixels: kept at `maxPixels`.
    static func fitted(_ data: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int,
              let height = facts[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) > maxPixels
        else { return data }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        let out = NSMutableData()
        guard let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let target = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil)
        else { return data }
        CGImageDestinationAddImage(target, small, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        return CGImageDestinationFinalize(target) ? out as Data : data
    }
}

/// Pictures of the screens: `pa-art:` ones from the open library, the rest
/// from the network or, for the demo, from the app.
final class LibraryImageSource: ImageSource, @unchecked Sendable {
    static let shared = LibraryImageSource()

    private let web = URLSessionImageSource()
    private let lock = NSLock()
    private var current: MusicBrowsing?

    var library: MusicBrowsing? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    func fetchImage(_ remoteURL: String) async throws -> Data {
        // PKG-013: pictures of the demo, in the app itself; no other file.
        if let file = URL(string: remoteURL), file.isFileURL {
            guard let own = Bundle.main.resourceURL?.standardizedFileURL.path,
                  file.standardizedFileURL.path.hasPrefix(own + "/")
            else { throw ImageSourceError.badURL(remoteURL) }
            return try Data(contentsOf: file)
        }
        guard let reference = MusicArtwork.reference(remoteURL) else { return try await web.fetchImage(remoteURL) }
        guard let library else { throw ImageSourceError.badURL(remoteURL) }
        return try await Task.detached(priority: .utility) {
            try MusicArtwork.fitted(library.artwork(reference))
        }.value
    }
}
