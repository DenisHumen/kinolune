// SPDX-License-Identifier: MPL-2.0
// TV-010 (ADR-NNNN): writes the Top Shelf snapshot for the extension.
//
// The home screen of an Apple TV is seen by everybody in the room, before
// any PIN. So the snapshot holds only what the active profile sees (the
// core filters the lists: rating limits, library access, personal media),
// and nothing at all while App Lock is on or the active profile has a PIN.
// Whatever cannot be read for sure is taken off, not left as it was.
import Foundation
import SwiftUI
import TVServices
import UIKit

final class TopShelfPublisher: @unchecked Sendable {
    /// Cards per section.
    static let sectionLimit = 10
    /// Poster size of a sectioned Top Shelf (HIG), in points; files are @2x.
    static let posterSize = CGSize(width: 404, height: 608)
    /// Posters fetched at the same time.
    static let parallelFetches = 4

    private let store: TopShelfStore?
    private let cache: ImageCache?
    private let source: ImageSource
    private let changed: @Sendable () -> Void

    private let lock = NSLock()
    /// Grows with every call: a slow publish never overwrites a newer one.
    private var generation = 0

    init(
        store: TopShelfStore? = .shared(),
        cache: ImageCache? = (try? StorageLayout.appContainer()).map { ImageCache(directory: $0.imagesDirectory) },
        source: ImageSource = URLSessionImageSource(),
        changed: @escaping @Sendable () -> Void = { TVTopShelfContentProvider.topShelfContentDidChange() }
    ) {
        self.store = store
        self.cache = cache
        self.source = source
        self.changed = changed
    }

    /// What `profile` watches may be shown on the home screen.
    static func mayShow(_ profile: TVProfile?, appLock: Bool) -> Bool {
        guard let profile, !appLock else { return false }
        return !profile.asksOwnPin
    }

    /// Takes everything off the home screen now: App Lock was turned on, the
    /// profile is changing, the library is gone.
    func withdraw() { withdraw(ifCurrent: nil) }

    /// With `mine`: only while that publish is the latest one. An older one
    /// must not take off what a newer one has written.
    private func withdraw(ifCurrent mine: Int?) {
        guard let store else { return }
        let removed = lock.withLock { () -> Bool in
            if let mine, mine != generation { return false }
            generation += 1
            let had = FileManager.default.fileExists(atPath: store.file.path)
            do {
                try store.clear()
            } catch {
                print("Top Shelf not cleared: \(error)")
            }
            return had
        }
        if removed { changed() }
    }

    /// Writes what the active profile of `library` watches and what is new
    /// in it, or withdraws when that may not be shown.
    ///
    /// The rows never wait for the network: they are written at once with
    /// the posters that are here, then, with `download`, again when missing
    /// posters have come.
    func publish(library: LibraryBrowsing, appLock: Bool, download: Bool = true) async {
        guard store != nil else { return }
        let mine = lock.withLock { () -> Int in
            generation += 1
            return generation
        }
        guard let (profile, home) = Self.read(library, appLock: appLock) else {
            return withdraw(ifCurrent: mine)
        }
        let selection = Self.select(home)
        let stillAllowed = { Self.read(library, appLock: appLock)?.profile == profile }

        let missing = await write(selection, posters: [:], mine: mine, stillAllowed: stillAllowed)
        guard download, !missing.isEmpty else { return }
        let posters = await fetch(missing, mine: mine)
        guard !posters.isEmpty else { return }
        _ = await write(selection, posters: posters, mine: mine, stillAllowed: stillAllowed)
    }

    private func isCurrent(_ mine: Int) -> Bool { lock.withLock { mine == generation } }

    /// Writes the snapshot of `selection`; returns the posters it has only
    /// placeholder art for.
    private func write(
        _ selection: (continueWatching: [TVItem], new: [TVItem]), posters: [String: Data],
        mine: Int, stillAllowed: () -> Bool
    ) async -> [String] {
        guard let store else { return [] }
        var art = Art(fetched: posters)
        var snapshot = TopShelfSnapshot()
        for item in selection.continueWatching {
            snapshot.continueWatching.append(await card(item, art: &art, in: store))
        }
        for item in selection.new {
            snapshot.new.append(await card(item, art: &art, in: store))
        }
        // The profile may have changed while posters were loading.
        guard stillAllowed() else {
            withdraw(ifCurrent: mine)
            return []
        }
        let written = lock.withLock { () -> Bool in
            guard mine == generation else { return false }
            do {
                return try save(snapshot, art: art, in: store)
            } catch {
                print("Top Shelf not written: \(error)")
                try? store.clear()
                return true
            }
        }
        if written { changed() }
        return art.missing
    }

    /// Posters that came, by URL; gives up when a newer publish has started.
    private func fetch(_ remotes: [String], mine: Int) async -> [String: Data] {
        await withTaskGroup(of: (String, Data?).self) { group in
            var waiting = remotes[...]
            func startNext() {
                guard isCurrent(mine), let remote = waiting.popFirst() else { return }
                group.addTask { (remote, await self.original(remote)) }
            }
            for _ in 0 ..< Self.parallelFetches { startNext() }
            var out: [String: Data] = [:]
            for await (remote, data) in group {
                out[remote] = data
                startNext()
            }
            return out
        }
    }

    /// The rows of Home as the active profile sees them; nil when they may
    /// not be shown or the profile changed during the read.
    private static func read(_ library: LibraryBrowsing, appLock: Bool) -> (profile: TVProfile, home: HomeContent)? {
        guard let service = library.profileService,
              let before = try? service.activeProfile(), mayShow(before, appLock: appLock),
              let home = try? library.home(rowLimit: sectionLimit),
              let after = try? service.activeProfile(), after == before
        else { return nil }
        return (after, home)
    }

    // MARK: Content

    /// «Continue Watching» and «New»: movies and shows together, the newest
    /// first, without what is in the first section already.
    static func select(_ home: HomeContent) -> (continueWatching: [TVItem], new: [TVItem]) {
        let continuing = Array(home.continueWatching.prefix(sectionLimit))
        let started = Set(continuing.flatMap { [$0.id, $0.showID].compactMap { $0 } })
        let fresh = newest(home.recentMovies, home.recentShows).filter { !started.contains($0.id) }
        return (continuing, Array(fresh.prefix(sectionLimit)))
    }

    /// Two rows, each the newest first, as one: by the date added, or in
    /// turn when a date is not known.
    private static func newest(_ a: [TVItem], _ b: [TVItem]) -> [TVItem] {
        var out: [TVItem] = []
        var (x, y) = (a[...], b[...])
        var turn = true
        while let first = x.first, let second = y.first {
            if let d1 = first.addedAt, let d2 = second.addedAt { turn = d1 >= d2 }
            if turn { out.append(x.removeFirst()) } else { out.append(y.removeFirst()) }
            turn.toggle()
        }
        return out + x + y
    }

    static func title(of item: TVItem) -> String {
        [item.cardTitle, item.episodeLabel].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Posters

    /// The picture files of one snapshot.
    private struct Art {
        /// Posters that have just come, by URL.
        var fetched: [String: Data]
        /// New files by name.
        var files: [String: Data] = [:]
        /// Every file the snapshot uses, also those written before.
        var names: Set<String> = []
        /// Posters to fetch, by URL.
        var missing: [String] = []
    }

    private func card(_ item: TVItem, art: inout Art, in store: TopShelfStore) async -> TopShelfSnapshot.Item {
        func card(_ name: String) -> TopShelfSnapshot.Item {
            art.names.insert(name)
            return TopShelfSnapshot.Item(
                id: item.id, title: Self.title(of: item), image: name,
                progress: item.progress, playable: item.kind != .show
            )
        }
        func isWritten(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: store.images.appendingPathComponent(name).path)
        }
        if let remote = item.posterURL?.absoluteString {
            let name = "p-" + ImageCache.key(for: remote) + ".jpg"
            // Episodes of one show share its poster.
            if art.files[name] != nil || isWritten(name) { return card(name) }
            if let data = art.fetched[remote] ?? cache?.data(for: remote), let poster = Self.fit(data) {
                art.files[name] = poster
                return card(name)
            }
            if !art.missing.contains(remote) { art.missing.append(remote) }
        }
        let name = "t-" + ImageCache.key(for: item.id + Self.title(of: item)) + ".jpg"
        if !isWritten(name) { art.files[name] = await Self.placeholder(item) }
        return card(name)
    }

    /// The bytes of a poster: from the cache of the app, else fetched into it.
    private func original(_ remote: String) async -> Data? {
        guard let cache else { return try? await source.fetchImage(remote) }
        return try? await cache.image(for: remote, from: source)
    }

    /// The poster filling the Top Shelf frame, never larger than it is.
    static func fit(_ data: Data) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let ratio = posterSize.width / posterSize.height
        let crop = min(pixels.width, pixels.height * ratio)
        let width = min(posterSize.width * 2, crop).rounded()
        let target = CGSize(width: width, height: (width / ratio).rounded())
        let scale = max(target.width / pixels.width, target.height / pixels.height)
        let drawn = CGSize(width: pixels.width * scale, height: pixels.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: 0.85) { _ in
            image.draw(in: CGRect(
                x: (target.width - drawn.width) / 2, y: (target.height - drawn.height) / 2,
                width: drawn.width, height: drawn.height
            ))
        }
    }

    /// The same quiet art as the cards of the app for an item without a
    /// poster.
    @MainActor
    private static func placeholder(_ item: TVItem) -> Data? {
        let width = PosterCard.width
        let art = PlaceholderArt(title: item.cardTitle, tint: item.paletteTint, icon: item.placeholderIcon)
            .frame(width: width, height: width * posterSize.height / posterSize.width)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: art)
        renderer.scale = posterSize.width * 2 / width
        renderer.isOpaque = true
        return renderer.uiImage?.jpegData(compressionQuality: 0.9)
    }

    // MARK: Files

    /// Under the lock. False when the home screen shows this already.
    private func save(_ snapshot: TopShelfSnapshot, art: Art, in store: TopShelfStore) throws -> Bool {
        let fm = FileManager.default
        let there = Set((try? fm.contentsOfDirectory(atPath: store.images.path)) ?? [])
        guard !snapshot.isEmpty else {
            let had = fm.fileExists(atPath: store.file.path)
            try store.clear()
            return had
        }
        if store.read() == snapshot, there == art.names { return false }
        try fm.createDirectory(at: store.images, withIntermediateDirectories: true)
        for (name, data) in art.files where !there.contains(name) {
            try data.write(to: store.images.appendingPathComponent(name), options: .atomic)
        }
        try store.write(snapshot)
        for name in there.subtracting(art.names) {
            try fm.removeItem(at: store.images.appendingPathComponent(name))
        }
        return true
    }
}
