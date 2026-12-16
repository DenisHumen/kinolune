// SPDX-License-Identifier: MPL-2.0
// TV-006: poster and backdrop files in Library/Caches (ADR-0223). The
// system may delete them at any time; ``LibraryStorage/recoverIfNeeded(images:library:rowLimit:force:)``
// and ``ImageCache/image(for:from:)`` fetch them again.
import Foundation
import ImageIO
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
    /// The answer is not a whole image: an error page, an empty or cut body.
    case notAnImage(String)
}

/// Downloads http(s) images. Its session has no HTTP cache: the files are
/// kept once, in ``ImageCache``.
struct URLSessionImageSource: ImageSource {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.urlCache = nil
        // A host that does not answer must not hold a poster for a minute.
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }()

    func fetchImage(_ remoteURL: String) async throws -> Data {
        guard let url = URL(string: remoteURL), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else { throw ImageSourceError.badURL(remoteURL) }
        let (data, response) = try await Self.session.data(from: url)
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

    /// Bytes of an image: from the cache, otherwise fetched and cached. A
    /// file that is not an image is fetched again; a full disk does not take
    /// the picture off the screen.
    func image(for remoteURL: String, from source: ImageSource) async throws -> Data {
        if let cached = data(for: remoteURL) {
            if Self.isImage(cached) { return cached }
            try? FileManager.default.removeItem(at: fileURL(for: remoteURL))
        }
        let data = try await source.fetchImage(remoteURL)
        guard Self.isImage(data) else { throw ImageSourceError.notAnImage(remoteURL) }
        try? store(data, for: remoteURL)
        return data
    }

    /// Whether `data` is a whole image of a known format; reads the
    /// structure, does not decode the pixels.
    static func isImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
        else { return false }
        // ImageIO calls a cut PNG or JPEG complete: look for its end mark.
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return data.range(of: Data("IEND".utf8), options: .backwards) != nil
        }
        if data.starts(with: [0xFF, 0xD8]) {
            return data.range(of: Data([0xFF, 0xD9]), options: .backwards) != nil
        }
        return true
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
