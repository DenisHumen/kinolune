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
    func withdraw() {
        guard let store else { return }
        let removed = lock.withLock { () -> Bool in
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
    func publish(library: LibraryBrowsing, appLock: Bool) async {
        guard let store else { return }
        let mine = lock.withLock { () -> Int in
            generation += 1
            return generation
        }
        guard let (profile, home) = Self.read(library, appLock: appLock) else {
            // Only if nothing newer started meanwhile.
            if lock.withLock({ mine == generation }) { withdraw() }
            return
        }
        var files: [String: Data] = [:]
        var snapshot = TopShelfSnapshot()
        let selection = Self.select(home)
        for item in selection.continueWatching {
            snapshot.continueWatching.append(await card(item, files: &files))
        }
        for item in selection.new {
            snapshot.new.append(await card(item, files: &files))
        }
        // The profile may have changed while posters were loading.
        guard Self.read(library, appLock: appLock)?.profile == profile else { return withdraw() }

        let written = lock.withLock { () -> Bool in
            guard mine == generation else { return false }
            do {
                return try save(snapshot, files: files, in: store)
            } catch {
                print("Top Shelf not written: \(error)")
                try? store.clear()
                return true
            }
        }
        if written { changed() }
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

    private func card(_ item: TVItem, files: inout [String: Data]) async -> TopShelfSnapshot.Item {
        var name = "t-" + ImageCache.key(for: item.id + Self.title(of: item)) + ".jpg"
        var poster: Data?
        if let remote = item.posterURL?.absoluteString, let data = await original(remote) {
            poster = Self.fit(data)
            if poster != nil { name = "p-" + ImageCache.key(for: remote) + ".jpg" }
        }
        if poster == nil { poster = await Self.placeholder(item) }
        files[name] = poster
        return TopShelfSnapshot.Item(
            id: item.id, title: Self.title(of: item), image: name,
            progress: item.progress, playable: item.kind != .show
        )
    }

    private func original(_ remote: String) async -> Data? {
        if let cached = cache?.data(for: remote) { return cached }
        guard let data = try? await source.fetchImage(remote) else { return nil }
        try? cache?.store(data, for: remote)
        return data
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
    private func save(_ snapshot: TopShelfSnapshot, files: [String: Data], in store: TopShelfStore) throws -> Bool {
        let fm = FileManager.default
        let there = Set((try? fm.contentsOfDirectory(atPath: store.images.path)) ?? [])
        guard !snapshot.isEmpty else {
            let had = fm.fileExists(atPath: store.file.path)
            try store.clear()
            return had
        }
        if store.read() == snapshot, there == Set(files.keys) { return false }
        try fm.createDirectory(at: store.images, withIntermediateDirectories: true)
        for (name, data) in files where !there.contains(name) {
            try data.write(to: store.images.appendingPathComponent(name), options: .atomic)
        }
        try store.write(snapshot)
        for name in there.subtracting(files.keys) {
            try fm.removeItem(at: store.images.appendingPathComponent(name))
        }
        return true
    }
}
