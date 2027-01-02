// SPDX-License-Identifier: MPL-2.0
// BUG-090: library art on screen comes from the image cache of TV-006
// (Caches/Kinolune/images): what recovery fetched after a purge is what the
// cards show, and what a card had to fetch stays for the next launch. Used
// like AsyncImage, which knows only the HTTP cache of the system.
import ImageIO
import SwiftUI
import UIKit

/// Images by URL: memory, then the files of ``ImageCache``, then the network.
final class CachedImageLoader: @unchecked Sendable {
    private let cache: ImageCache?
    private let source: ImageSource
    /// Decoded images; NSCache is thread-safe and empties itself when
    /// memory is short.
    private let memory = NSCache<NSString, UIImage>()

    /// The loader of the running app.
    static let shared = CachedImageLoader(
        cache: (try? StorageLayout.appContainer()).map { ImageCache(directory: $0.imagesDirectory) },
        source: DemoFilms.current.map { _ in DemoImageSource() } ?? LibraryImageSource.shared
    )

    init(cache: ImageCache?, source: ImageSource = URLSessionImageSource()) {
        self.cache = cache
        self.source = source
        memory.totalCostLimit = 96 * 1024 * 1024
    }

    /// The image if it is already decoded: no flash of the placeholder.
    func ready(_ url: URL, pixels: Int? = nil) -> UIImage? { memory.object(forKey: Self.key(url, pixels)) }

    /// The side of an album card in pixels: a 4K screen has two in a point.
    static let cardPixels = 520

    /// What can be shown at once: the page of an album starts with the
    /// picture of its card until the whole one is decoded (BUG-734).
    func atOnce(_ url: URL, pixels: Int? = nil) -> UIImage? {
        ready(url, pixels: pixels) ?? (pixels == nil ? ready(url, pixels: Self.cardPixels) : nil)
    }

    private static func key(_ url: URL, _ pixels: Int?) -> NSString {
        (pixels.map { "\($0) " } ?? "") + url.absoluteString as NSString
    }

    /// Loads and decodes off the main actor; nil when it cannot be had.
    /// `pixels`: the side of a small card, for a picture made for the whole
    /// screen (BUG-734); nil: as it is in the file.
    func image(_ url: URL, pixels: Int? = nil) async -> UIImage? {
        if let ready = ready(url, pixels: pixels) { return ready }
        guard let data = await data(url), let image = await Self.decoded(data, pixels: pixels) else { return nil }
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        memory.setObject(image, forKey: Self.key(url, pixels), cost: cost)
        return image
    }

    /// Before the next try of a picture that failed; the last one repeats.
    static let pauses: [Duration] = [.seconds(3), .seconds(10), .seconds(30), .seconds(60)]

    /// BUG-807: asks again until the picture is there, so a card does not
    /// stay blank after the network returns; nil when the task is cancelled.
    /// A file of the app and a live frame, which soon has another address,
    /// are asked for once.
    func imageWhenThere(
        _ url: URL, pixels: Int? = nil, pauses: [Duration] = CachedImageLoader.pauses
    ) async -> UIImage? {
        var left = pauses[...]
        while !Task.isCancelled {
            if let image = await image(url, pixels: pixels) { return image }
            guard !url.isFileURL, !LivePreview.matches(url), let pause = left.first else { return nil }
            if left.count > 1 { left.removeFirst() }
            do { try await Task.sleep(for: pause) } catch { return nil }
        }
        return nil
    }

    private static func decoded(_ data: Data, pixels: Int?) async -> UIImage? {
        if let pixels, let small = small(data, pixels: pixels) { return small }
        guard let full = UIImage(data: data) else { return nil }
        return await full.byPreparingForDisplay() ?? full
    }

    /// Decoded so that the shorter side still fills a card of `pixels`.
    private static func small(_ data: Data, pixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int,
              let height = facts[kCGImagePropertyPixelHeight] as? Int,
              min(width, height) > pixels
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels * max(width, height) / min(width, height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    /// The file of an image: cached, else fetched and cached.
    func data(_ url: URL) async -> Data? {
        let remote = url.absoluteString
        // BUG-734: a frame of a live stream is old in a minute: not on disk.
        if LivePreview.matches(url) {
            guard let frame = try? await source.fetchImage(remote), ImageCache.isImage(frame) else { return nil }
            return frame
        }
        guard let cache else { return try? await source.fetchImage(remote) }
        return try? await cache.image(for: remote, from: source)
    }

    /// Settings → Clear Image Cache.
    func forget() { memory.removeAllObjects() }
}

/// BUG-734: Twitch gives the picture of a live stream one address for ever
/// (TWI-043 is the same in the Flutter app).
enum LivePreview {
    static func matches(_ url: URL) -> Bool { url.absoluteString.contains("/previews-ttv/") }

    /// The address with the minute the section was read: a new one is loaded
    /// again.
    static func url(_ preview: String?, fetchedAt: Date?) -> URL? {
        guard let url = TVItem.imageURL(preview), matches(url), let fetchedAt else { return TVItem.imageURL(preview) }
        let minute = Int(fetchedAt.timeIntervalSince1970 / 60)
        return URL(string: url.absoluteString + (url.query() == nil ? "?" : "&") + "v=\(minute)") ?? url
    }

    /// Two frames of one stream.
    static func same(_ a: URL, _ b: URL) -> Bool {
        matches(a) && matches(b) && a.host() == b.host() && a.path() == b.path()
    }
}

/// The image of `url` filling its frame, clear until it is there.
struct CachedImage: View {
    let url: URL
    /// The side of a small card in pixels; nil: the whole picture.
    var pixels: Int?
    var loader = CachedImageLoader.shared
    @State private var loaded: (url: URL, image: UIImage)?

    private var ready: UIImage? {
        if let loaded, loaded.url == url { return loaded.image }
        return loader.ready(url, pixels: pixels)
    }

    /// The frame before, or the picture of the card, stays until the new one
    /// is there.
    private var shown: UIImage? {
        if let ready { return ready }
        if let loaded, LivePreview.same(loaded.url, url) { return loaded.image }
        return loader.atOnce(url, pixels: pixels)
    }

    var body: some View {
        ZStack {
            if let shown {
                Image(uiImage: shown)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
            } else {
                Color.clear
            }
        }
        .task(id: url) {
            if let ready {
                // Kept for the next minute, when the address is another.
                if LivePreview.matches(url) { loaded = (url, ready) }
                return
            }
            guard let image = await loader.imageWhenThere(url, pixels: pixels), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { loaded = (url, image) }
        }
    }
}
