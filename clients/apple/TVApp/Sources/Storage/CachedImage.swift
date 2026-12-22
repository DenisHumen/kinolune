// SPDX-License-Identifier: MPL-2.0
// BUG-090: library art on screen comes from the image cache of TV-006
// (Caches/Kinolune/images): what recovery fetched after a purge is what the
// cards show, and what a card had to fetch stays for the next launch. Used
// like AsyncImage, which knows only the HTTP cache of the system.
import SwiftUI
import UIKit

/// Images by URL: memory, then the files of ``ImageCache``, then the network.
final class CachedImageLoader: @unchecked Sendable {
    private let cache: ImageCache?
    private let source: ImageSource
    /// Decoded images; NSCache is thread-safe and empties itself when
    /// memory is short.
    private let memory = NSCache<NSURL, UIImage>()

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
    func ready(_ url: URL) -> UIImage? { memory.object(forKey: url as NSURL) }

    /// Loads and decodes off the main actor; nil when it cannot be had.
    func image(_ url: URL) async -> UIImage? {
        if let ready = ready(url) { return ready }
        guard let data = await data(url), let decoded = UIImage(data: data) else { return nil }
        let image = await decoded.byPreparingForDisplay() ?? decoded
        let cost = Int(image.size.width * image.scale * image.size.height * image.scale) * 4
        memory.setObject(image, forKey: url as NSURL, cost: cost)
        return image
    }

    /// The file of an image: cached, else fetched and cached.
    func data(_ url: URL) async -> Data? {
        let remote = url.absoluteString
        guard let cache else { return try? await source.fetchImage(remote) }
        return try? await cache.image(for: remote, from: source)
    }

    /// Settings → Clear Image Cache.
    func forget() { memory.removeAllObjects() }
}

/// The image of `url` filling its frame, clear until it is there.
struct CachedImage: View {
    let url: URL
    var loader = CachedImageLoader.shared
    @State private var loaded: (url: URL, image: UIImage)?

    private var shown: UIImage? {
        if let loaded, loaded.url == url { return loaded.image }
        return loader.ready(url)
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
            guard shown == nil, let image = await loader.image(url), !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { loaded = (url, image) }
        }
    }
}
