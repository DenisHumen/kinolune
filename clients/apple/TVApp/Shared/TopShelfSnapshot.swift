// SPDX-License-Identifier: MPL-2.0
// TV-010 (ADR-NNNN): what the app hands to the Top Shelf extension. Compiled
// into both targets, so nothing here may need the core or SwiftUI.
//
// The app writes a small JSON file and ready-made poster files into the App
// Group container; the extension only reads them. No file means «show the
// static Top Shelf image»: App Lock, a profile with a PIN, an empty library.
import Foundation

struct TopShelfSnapshot: Codable, Equatable, Sendable {
    /// Files of another version are ignored (the app writes a new one).
    static let currentVersion = 1

    struct Item: Codable, Equatable, Sendable {
        /// Library id (`m…`, `s…`, `e…`).
        var id: String
        /// Line under the focused card.
        var title: String
        /// File name in ``TopShelfStore/images``.
        var image: String
        /// Watched part, 0…1, of an item in progress.
        var progress: Double?
        /// Play on the remote starts it; a show opens its page.
        var playable: Bool
    }

    var version = TopShelfSnapshot.currentVersion
    var continueWatching: [Item] = []
    var new: [Item] = []

    var isEmpty: Bool { continueWatching.isEmpty && new.isEmpty }
    var items: [Item] { continueWatching + new }
}

/// The files of the snapshot in the App Group container.
struct TopShelfStore: Equatable, Sendable {
    /// App Group of the app and the extension (TVApp/project.yml).
    static let appGroup = "group.app.kinolune.tv"

    let directory: URL

    var file: URL { directory.appendingPathComponent("top-shelf.json") }
    var images: URL { directory.appendingPathComponent("images", isDirectory: true) }

    init(directory: URL) { self.directory = directory }

    /// The shared store; nil without the App Group entitlement. On an Apple
    /// TV an App Group container is writable only under Library/Caches, and
    /// the system may empty it: then the static image shows until the app
    /// writes it again.
    static func shared(fileManager: FileManager = .default) -> TopShelfStore? {
        fileManager.containerURL(forSecurityApplicationGroupIdentifier: appGroup).map {
            TopShelfStore(directory: $0.appendingPathComponent("Library/Caches/TopShelf", isDirectory: true))
        }
    }

    /// The snapshot; nil when there is none, or it is of another version.
    func read() -> TopShelfSnapshot? {
        guard let data = try? Data(contentsOf: file),
              let snapshot = try? JSONDecoder().decode(TopShelfSnapshot.self, from: data),
              snapshot.version == TopShelfSnapshot.currentVersion, !snapshot.isEmpty
        else { return nil }
        return snapshot
    }

    func write(_ snapshot: TopShelfSnapshot) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    }

    /// Takes everything off the home screen: the list and the posters.
    func clear() throws {
        for url in [file, images] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

/// Links of the Top Shelf cards: `kinolune-tv://item/<id>` opens the page,
/// `kinolune-tv://play/<id>` plays from where the viewer stopped.
enum TopShelfLink: Equatable, Sendable {
    case item(String)
    case play(String)

    static let scheme = "kinolune-tv"

    var url: URL {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        switch self {
        case let .item(id): (parts.host, parts.path) = ("item", "/" + id)
        case let .play(id): (parts.host, parts.path) = ("play", "/" + id)
        }
        // Scheme, host and an absolute path always make a URL.
        return parts.url!
    }

    /// Any app may open a link: only a library id of a movie, show or
    /// episode passes.
    init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, url.query == nil, url.fragment == nil else { return nil }
        let id = String(url.path.dropFirst())
        guard id.wholeMatch(of: /[mse][0-9]{1,18}/) != nil else { return nil }
        switch url.host {
        case "item": self = .item(id)
        case "play" where !id.hasPrefix("s"): self = .play(id)
        default: return nil
        }
    }
}
