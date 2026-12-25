// SPDX-License-Identifier: MPL-2.0
// EXT-005: a picture of a title. The iPhone may not have it: then `empty`
// stays, and nothing waits for it.
import SwiftUI
import UIKit
import WatchRemoteKit

struct Art<Empty: View>: View {
    @EnvironmentObject private var library: WatchLibrary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: UIImage?
    private let card: WatchCard
    private let shape: WatchShape
    private let tile: Color
    private let empty: Empty

    init(_ card: WatchCard, _ shape: WatchShape, tile: Color = WatchPalette.tile, @ViewBuilder empty: () -> Empty) {
        self.card = card
        self.shape = shape
        self.tile = tile
        self.empty = empty()
        // A picture seen a moment ago is there with the first frame.
        _image = State(initialValue: card.picture(shape).flatMap(ArtMemory.image))
    }

    var body: some View {
        tile
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                } else {
                    empty
                }
            }
            .clipped()
            .accessibilityHidden(true)
            .task(id: card.picture(shape)) { await load() }
    }

    private func load() async {
        guard let key = card.picture(shape) else {
            image = nil
            return
        }
        if let known = ArtMemory.image(key) {
            image = known
            return
        }
        let wiped = library.epoch
        guard let data = await library.art(card, shape), let new = UIImage(data: data),
              !Task.isCancelled, wiped == library.epoch
        else { return }
        ArtMemory.keep(new, key)
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { image = new }
    }
}

extension Art where Empty == EmptyView {
    init(_ card: WatchCard, _ shape: WatchShape, tile: Color = WatchPalette.tile) {
        self.init(card, shape, tile: tile) { EmptyView() }
    }
}

/// Decoded pictures of the last screens. Wiped with everything else when
/// another profile or a lock comes (RootScreen).
enum ArtMemory {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 60
        return cache
    }()

    static func image(_ key: String) -> UIImage? { images.object(forKey: key as NSString) }
    static func keep(_ image: UIImage, _ key: String) { images.setObject(image, forKey: key as NSString) }
    static func wipe() { images.removeAllObjects() }
}

/// A small picture in a row.
struct Thumb: View {
    let card: WatchCard
    let shape: WatchShape

    var body: some View {
        Art(card, shape) {
            Image(systemName: card.kind == .movie ? "film" : "tv")
                .font(.footnote)
                .foregroundStyle(WatchPalette.current.muted)
        }
        .frame(width: shape == .wide ? 46 : 30, height: shape == .wide ? 30 : 44)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
