// SPDX-License-Identifier: MPL-2.0
// TV-006: poster and backdrop files in Library/Caches (ADR-NNNN). The
// system may delete them at any time; ``LibraryStorage/recoverIfNeeded(images:refresher:force:)`` and
// ``LibraryStorage/image(for:from:)`` fetch them again.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking // Linux check builds only
#endif

/// Where images come from when they are not cached: the media server, a
/// metadata provider or a source. The app uses ``URLSessionImageSource``.
protocol ImageSource: Sendable {
    func fetchImage(_ remoteURL: String) async throws -> Data
}

enum ImageSourceError: Error, Equatable {
    case badURL(String)
    case status(Int)
}

/// Downloads http(s) images with the shared URL session.
struct URLSessionImageSource: ImageSource {
    func fetchImage(_ remoteURL: String) async throws -> Data {
        guard let url = URL(string: remoteURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { throw ImageSourceError.badURL(remoteURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200 ..< 300).contains(http.statusCode) {
            throw ImageSourceError.status(http.statusCode)
        }
        return data
    }
}

/// Files of cached images, one per remote URL.
struct ImageCache: Sendable {
    let directory: URL

    /// File of `remoteURL` in the cache (it may not exist).
    func fileURL(for remoteURL: String) -> URL {
        directory.appendingPathComponent(Self.key(for: remoteURL) + ".img")
    }

    func contains(_ remoteURL: String) -> Bool {
        FileManager.default.fileExists(atPath: fileURL(for: remoteURL).path)
    }

    func data(for remoteURL: String) -> Data? {
        try? Data(contentsOf: fileURL(for: remoteURL))
    }

    func store(_ data: Data, for remoteURL: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL(for: remoteURL), options: .atomic)
    }

    /// Bytes on disk.
    var size: Int64 { StorageLayout.size(of: directory) }

    /// Stable file name for a URL: two 64-bit FNV-1a hashes (forward and
    /// with another seed) and the length, in hex. No CryptoKit needed.
    static func key(for remoteURL: String) -> String {
        let bytes = Array(remoteURL.utf8)
        func fnv(_ seed: UInt64) -> UInt64 {
            var hash = seed
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x100_0000_01B3
            }
            return hash
        }
        let a = fnv(0xCBF2_9CE4_8422_2325)
        let b = fnv(0x8422_2325_CBF2_9CE4)
        return String(format: "%016llx%016llx-%x", a, b, bytes.count)
    }
}
