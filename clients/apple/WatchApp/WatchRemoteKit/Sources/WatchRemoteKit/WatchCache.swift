// SPDX-License-Identifier: MPL-2.0
// EXT-005: what the watch keeps between two launches: the home screen and the
// pictures it has shown. WatchLibrary writes here only while the iPhone allows
// it (`keep`). The ages are in home.json: file dates are never read.
import Foundation

@MainActor
public final class WatchCache {
    struct Picture: Equatable {
        var key: String
        var at: Date
        var size: Int
    }

    /// The licence of the pictures allows longer.
    static let pictureAge: TimeInterval = 30 * 24 * 3600
    static let picturesLimit = 20_000_000
    /// Of home.json.
    private static let format = 1

    /// The home screen as it was last seen.
    private(set) var home: WatchHome?
    /// The one not used the longest is first.
    private(set) var pictures: [Picture] = []

    private let directory: URL
    private var index: URL { directory.appendingPathComponent("home.json") }
    private var changed = false

    /// Nil: `watch` in the caches of the app.
    public init(directory: URL? = nil) {
        self.directory = directory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("watch", isDirectory: true)
        read()
    }

    private func read() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let data = try? Data(contentsOf: index)
        // It is there and closed: the watch is locked. Nothing is lost yet.
        if data == nil, names.contains(index.lastPathComponent) { return }
        if let data,
           let m = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           m["v"] as? Int == Self.format,
           let home = (m["home"] as? [String: Any]).flatMap(WatchHome.init) {
            self.home = home
            pictures = (m["pictures"] as? [Any] ?? []).compactMap {
                guard let p = $0 as? [String: Any], let key = p["key"] as? String, Self.valid(key),
                      let at = p["at"] as? Double, let size = p["size"] as? Int
                else { return nil }
                return Picture(key: key, at: Date(timeIntervalSince1970: at), size: size)
            }
        }
        // Left by a launch that ended between a picture and home.json.
        let known = Set(pictures.map(\.key) + (home == nil ? [] : [index.lastPathComponent]))
        for name in names where !known.contains(name) { remove(name) }
    }

    func save(_ home: WatchHome) {
        guard home != self.home else { return flush() }
        self.home = home
        changed = true
        flush()
    }

    func picture(_ key: String, at now: Date) -> Data? {
        guard let i = pictures.firstIndex(where: { $0.key == key }) else { return nil }
        let picture = pictures.remove(at: i)
        changed = true
        guard Self.fresh(picture, at: now), let data = try? Data(contentsOf: file(key)) else {
            remove(key)
            return nil
        }
        pictures.append(picture)
        return data
    }

    /// Call `flush` after the last one.
    func store(_ data: Data, key: String, at now: Date) {
        guard Self.valid(key), write(data, to: file(key)) else { return }
        pictures.removeAll { $0.key == key }
        pictures.append(Picture(key: key, at: now, size: data.count))
        changed = true
        prune(at: now)
    }

    /// Too old, then too many.
    func prune(at now: Date) {
        for picture in pictures where !Self.fresh(picture, at: now) { remove(picture.key) }
        let kept = pictures.filter { Self.fresh($0, at: now) }
        var size = kept.reduce(0) { $0 + $1.size }, first = 0
        while size > Self.picturesLimit, first < kept.count {
            remove(kept[first].key)
            size -= kept[first].size
            first += 1
        }
        guard kept.count - first != pictures.count else { return }
        pictures = Array(kept.dropFirst(first))
        changed = true
    }

    func flush() {
        guard changed, let home else { return }
        let m: [String: Any] = [
            "v": Self.format, "home": home.message,
            "pictures": pictures.map {
                ["key": $0.key, "at": $0.at.timeIntervalSince1970, "size": $0.size] as [String: Any]
            },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: m), write(data, to: index) else { return }
        changed = false
    }

    func wipe() {
        home = nil
        pictures = []
        changed = false
        // Also what could not be read: the watch may have been locked then.
        try? FileManager.default.removeItem(at: directory)
    }

    private static func fresh(_ picture: Picture, at now: Date) -> Bool {
        // A day into the future: the clock was changed.
        (-86400..<pictureAge).contains(now.timeIntervalSince(picture.at))
    }

    /// A key is a name of a file here: 16 hex digits and nothing else.
    private static func valid(_ key: String) -> Bool {
        key.count == 16 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func file(_ key: String) -> URL { directory.appendingPathComponent(key) }

    private func remove(_ name: String) {
        try? FileManager.default.removeItem(at: file(name))
    }

    private func write(_ data: Data, to url: URL) -> Bool {
        var options: Data.WritingOptions = .atomic
        #if os(watchOS)
        options.insert(.completeFileProtection)
        #endif
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: options)
            return true
        } catch {
            return false
        }
    }
}
