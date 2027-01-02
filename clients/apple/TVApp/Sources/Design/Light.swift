// SPDX-License-Identifier: MPL-2.0
// DSN-055: the light of a page comes from the picture of its film
// (docs/design/tvos-glass-light.md, section 3.6). Every picture is prepared
// once, off the main thread: nothing is blurred or masked while it is shown.
//  - LightArt: which files the light of an item is made of.
//  - LightStore: the soft light and the sharp picture, ready to draw.
//  - LampShade: how dark the picture is where text stands. Pure functions.
//  - LampBackground: the background of a page.
import CoreImage
import ImageIO
import os
import SwiftUI
import UIKit

/// The files the light of an item is made of.
struct LightArt: Hashable, Sendable {
    /// Any picture of the item: only its colours are seen.
    var soft: URL
    /// A wide picture good enough for the whole screen.
    var sharp: URL?

    /// An episode is lit by its show: its own still is too small for the
    /// screen, and the picture does not change from episode to episode.
    init?(_ item: TVItem, show: TVItem? = nil) {
        if item.kind == .episode {
            guard let url = show?.backdropURL ?? show?.posterURL ?? item.posterURL ?? item.backdropURL else { return nil }
            soft = url
            sharp = show?.backdropURL
        } else {
            guard let url = item.backdropURL ?? item.posterURL else { return nil }
            soft = url
            sharp = item.backdropURL
        }
    }

    /// DSN-077: what a step of the focus may show next, the likeliest first:
    /// the two cards after `index` and the one before. Episodes of one show
    /// have one picture.
    static func around(_ index: Int, of arts: [LightArt?]) -> [LightArt] {
        guard arts.indices.contains(index) else { return [] }
        var near: [LightArt] = []
        for place in [index + 1, index - 1, index + 2] where arts.indices.contains(place) {
            guard let art = arts[place], art.sharp != nil, art != arts[index], !near.contains(art) else { continue }
            near.append(art)
        }
        return near
    }
}

// MARK: - Store

/// Prepared pictures by URL; NSCache is thread-safe and lets go of them when
/// memory is short.
final class LightStore: @unchecked Sendable {
    static let shared = LightStore { url in
        url.isFileURL ? try? Data(contentsOf: url) : await CachedImageLoader.shared.data(url)
    }

    static let softSize = CGSize(width: 480, height: 270)
    /// A narrower source on the whole screen is a blur by itself.
    static let leastSharpWidth = 1000
    /// The picture stands higher by this share of the screen: the text is
    /// below, and faces come to the free part above it.
    static let lift = 0.1
    /// The mean brightness a picture may have before it is covered.
    static let brightness = 0.35
    static let mostCover = 0.4

    private let read: @Sendable (URL) async -> Data?
    private let softImages = NSCache<NSURL, UIImage>()
    private let sharpImages = NSCache<NSURL, UIImage>()
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    /// Pictures on their way: two who want one wait for the same.
    private let making = OSAllocatedUnfairLock(initialState: [URL: Task<UIImage?, Never>]())
    /// Read, and too small for the screen: not worth another try.
    private let small = OSAllocatedUnfairLock(initialState: Set<URL>())

    init(read: @escaping @Sendable (URL) async -> Data?) {
        self.read = read
        softImages.countLimit = 24
        // The one on the screen, the one before, and those around the focus.
        sharpImages.countLimit = 6
    }

    func readySoft(_ art: LightArt) -> UIImage? { softImages.object(forKey: art.soft as NSURL) }

    func readySharp(_ art: LightArt) -> UIImage? {
        art.sharp.flatMap { sharpImages.object(forKey: $0 as NSURL) }
    }

    func soft(_ art: LightArt) async -> UIImage? {
        if let ready = readySoft(art) { return ready }
        guard let data = await read(art.soft), !Task.isCancelled else { return nil }
        let image = await Task.detached(priority: .userInitiated) { self.makeSoft(data) }.value
        if let image { softImages.setObject(image, forKey: art.soft as NSURL) }
        return image
    }

    func sharp(_ art: LightArt, priority: TaskPriority = .userInitiated) async -> UIImage? {
        guard let url = art.sharp else { return nil }
        if let ready = readySharp(art) { return ready }
        let task = making.withLock { making in
            if let task = making[url] { return task }
            let task = Task.detached(priority: priority) { [self] in
                let image = await prepareSharp(url)
                self.making.withLock { $0[url] = nil }
                return image
            }
            making[url] = task
            return task
        }
        return await task.value
    }

    private func prepareSharp(_ url: URL) async -> UIImage? {
        guard let data = await read(url) else { return nil }
        guard let image = makeSharp(data) else {
            if Self.width(of: data) > 0 { small.withLock { _ = $0.insert(url) } }
            return nil
        }
        sharpImages.setObject(image, forKey: url as NSURL)
        return image
    }

    /// Whether the item has no picture for the whole screen, whoever asks.
    func hasNoSharp(_ art: LightArt) -> Bool {
        guard let url = art.sharp else { return true }
        return small.withLock { $0.contains(url) }
    }

    /// The picture if it is ready or will be in a moment: nobody sees that
    /// the one before stays a little longer.
    func sharp(_ art: LightArt, within patience: Duration) async -> UIImage? {
        if let ready = readySharp(art) { return ready }
        guard !hasNoSharp(art) else { return nil }
        Task { await sharp(art) }
        let end = ContinuousClock.now + patience
        while ContinuousClock.now < end, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            if let ready = readySharp(art) { return ready }
        }
        return nil
    }

    /// The light of the first cards, one after another: a step of the focus
    /// then finds it ready.
    func warm(_ arts: [LightArt]) async {
        for art in arts where !Task.isCancelled { _ = await soft(art) }
    }

    /// The pictures a step away (DSN-077), in the free time of the processor.
    func prepare(_ arts: [LightArt]) async {
        for art in arts where !Task.isCancelled && !hasNoSharp(art) { _ = await sharp(art, priority: .utility) }
    }

    /// How much black goes over a picture of this mean brightness.
    static func cover(brightness mean: Double) -> Double {
        guard mean > brightness else { return 0 }
        return min(mostCover, 1 - brightness / mean)
    }

    // MARK: Making

    private static func thumbnail(_ data: Data, longSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide
        ] as CFDictionary)
    }

    static func width(of data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return 0 }
        return facts[kCGImagePropertyPixelWidth] as? Int ?? 0
    }

    private func mean(_ image: CIImage) -> Double {
        let area = CIVector(cgRect: image.extent)
        let output = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: area])
        var px = [UInt8](repeating: 0, count: 4)
        context.render(
            output, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBA8, colorSpace: nil
        )
        return (0.2126 * Double(px[0]) + 0.7152 * Double(px[1]) + 0.0722 * Double(px[2])) / 255
    }

    /// `image` filling `size` from its middle.
    private static func fill(_ image: CGSize, _ size: CGSize) -> CGRect {
        let scale = max(size.width / image.width, size.height / image.height)
        let w = image.width * scale, h = image.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    func makeSoft(_ data: Data) -> UIImage? {
        guard let small = Self.thumbnail(data, longSide: 128) else { return nil }
        let source = CIImage(cgImage: small)
        let size = Self.softSize
        let place = Self.fill(source.extent.size, size)
        let keep = 1 - Self.cover(brightness: mean(source))
        let image = source
            .transformed(by: CGAffineTransform(scaleX: place.width / source.extent.width, y: place.height / source.extent.height))
            .transformed(by: CGAffineTransform(translationX: place.minX, y: place.minY))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 45)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: keep, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: keep, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: keep, w: 0)
            ])
            .cropped(to: CGRect(origin: .zero, size: size))
        return context.createCGImage(image, from: image.extent).map { UIImage(cgImage: $0) }
    }

    func makeSharp(_ data: Data) -> UIImage? {
        let width = Self.width(of: data)
        guard width >= Self.leastSharpWidth, let picture = Self.thumbnail(data, longSide: min(1920, width)),
              let small = Self.thumbnail(data, longSide: 64)
        else { return nil }
        let size = CGSize(width: picture.width, height: (picture.width * 9 + 8) / 16)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = 1
        format.preferredRange = .standard
        let cover = Self.cover(brightness: mean(CIImage(cgImage: small)))
        return UIGraphicsImageRenderer(size: size, format: format).image { drawing in
            let all = CGRect(origin: .zero, size: size)
            UIColor(V2.palette.bg).setFill()
            drawing.fill(all)
            var place = Self.fill(CGSize(width: picture.width, height: picture.height), size)
            place.origin.y -= size.height * Self.lift
            UIImage(cgImage: picture).draw(in: place)
            UIColor.black.withAlphaComponent(cover).setFill()
            drawing.fill(all, blendMode: .normal)
        }
    }
}

// MARK: - Shade

/// The dark of the room over the picture where words stand. Points of a
/// 1920 × 1080 screen from its top left corner.
enum LampShade {
    enum Page: Hashable { case home, film, show }

    static let size = CGSize(width: 1920, height: 1080)
    /// Under the tabs: white in a picture stays white below the mean.
    static let top = 0.60
    static let side = 0.82
    static let sideHighContrast = 0.88

    /// 0 before `a`, 1 after `b`, smooth between.
    static func smooth(_ a: Double, _ b: Double, _ v: Double) -> Double {
        let t = min(1, max(0, (v - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }

    private static func bottomEdges(_ page: Page) -> (Double, Double) { page == .show ? (300, 660) : (420, 830) }

    /// Top and bottom are one gradient: a layer less.
    static func vertical(_ page: Page, y: Double) -> Double {
        let up = top * (1 - smooth(115, 300, y))
        let (a, b) = bottomEdges(page)
        return 1 - (1 - up) * (1 - smooth(a, b, y))
    }

    static func left(_ page: Page, x: Double, y: Double, highContrast: Bool = false) -> Double {
        let most = highContrast ? sideHighContrast : side
        switch page {
        case .home: return 0
        case .film: return most * (1 - smooth(0.82, 1.08, radius(x: x, y: y)))
        case .show: return most * (1 - smooth(1060, 1560, x))
        }
    }

    /// The distance from the bottom left corner in screens.
    static func radius(x: Double, y: Double) -> Double {
        hypot(x / size.width, (size.height - y) / size.height)
    }

    /// The share of the room's dark over the picture at a point.
    static func over(_ page: Page, x: Double, y: Double, highContrast: Bool = false) -> Double {
        1 - (1 - vertical(page, y: y)) * (1 - left(page, x: x, y: y, highContrast: highContrast))
    }

    private static func steps(_ a: Double, _ b: Double) -> [Double] { (0 ... 9).map { a + (b - a) * Double($0) / 9 } }

    static func verticalStops(_ page: Page, _ color: Color) -> [Gradient.Stop] {
        let (a, b) = bottomEdges(page)
        let places = Set([0, size.height] + steps(115, 300) + steps(a, b)).sorted()
        return places.map { .init(color: color.opacity(vertical(page, y: $0)), location: $0 / size.height) }
    }

    /// Along the radius of a film, along the width of a show.
    static func leftStops(_ page: Page, _ color: Color, highContrast: Bool) -> [Gradient.Stop] {
        let most = highContrast ? sideHighContrast : side
        let (a, b) = page == .film ? (0.82, 1.08) : (1060 / size.width, 1560 / size.width)
        return ([0] + steps(a, b)).map { .init(color: color.opacity(most * (1 - smooth(a, b, $0))), location: $0) }
    }
}

private struct LampShadeView: View {
    let page: LampShade.Page
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let bg = V2.palette.bg
        let stops = LampShade.leftStops(page, bg, highContrast: contrast == .increased)
        ZStack {
            LinearGradient(stops: LampShade.verticalStops(page, bg), startPoint: .top, endPoint: .bottom)
            switch page {
            case .home:
                EmptyView()
            case .film:
                // The stops are places on the radius: the gradient is one
                // radius long and a little more.
                EllipticalGradient(
                    stops: stops.map { .init(color: $0.color, location: $0.location / 1.08) },
                    center: .bottomLeading, startRadiusFraction: 0, endRadiusFraction: 1.08
                )
            case .show:
                LinearGradient(stops: stops, startPoint: .leading, endPoint: .trailing)
            }
        }
    }
}

// MARK: - Background

/// How the picture of a page changes (DSN-077). A step goes from picture to
/// picture; a walk along a row flows from colour to colour, and the picture
/// comes when the focus rests.
enum LampPace {
    /// Two steps closer than this are a walk.
    static let walk = 0.35
    /// How long the picture before waits for the next one.
    static let patience = Duration.milliseconds(140)
    /// The focus has come to rest after a walk.
    static let rest = Duration.milliseconds(180)
    /// Picture over picture, and out of the colour.
    static let picture = 0.42
    static let colour = 0.34
    /// The new picture comes a little large and from the side of the step,
    /// and settles longer than it appears.
    static let settle = 0.95
    static let scale = 1.035
    static let shift = 26.0
    /// The colour moves while it waits for its picture.
    static let drift = 2.4
    static let driftScale = 1.2
    static let driftShift = 120.0

    static func isWalk(since last: Date, now: Date) -> Bool { now.timeIntervalSince(last) < walk }

    /// 1 to the right, -1 to the left; 0 when the places are not known.
    static func side(from old: Int?, to new: Int?) -> Double {
        guard let old, let new, old != new else { return 0 }
        return new > old ? 1 : -1
    }
}

/// The background of a page about a film: the even tone of its poster, its
/// picture or its soft light, the shade of the page.
struct LampBackground: View {
    /// The item whose poster gives the tone.
    let item: TVItem?
    let art: LightArt?
    let page: LampShade.Page
    /// Off while the focus is below what the picture is about.
    var picture = true
    /// The place of the item in its row, and what stands around it.
    var place: Int?
    var near: [LightArt] = []

    private struct Layer: Identifiable {
        let id = UUID()
        /// nil: the room.
        let image: UIImage?
        let isPicture: Bool
        let seconds: Double
        let side: Double
        /// It has come up: shown again after a shelf below, it just stands.
        var arrived = false
    }

    /// From the bottom up; each comes up over those before, so a change that
    /// is cut short goes on from what is on the screen.
    @State private var layers: [Layer] = []
    /// Nothing but the top layer is left.
    @State private var still = false
    @State private var shownArt: LightArt?
    @State private var wanted: LightArt?
    @State private var lastPlace: Int?
    @State private var lastStep = Date.distantPast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private static let most = 5

    private var showsPicture: Bool { layers.last?.isPicture == true }

    var body: some View {
        ZStack {
            // A picture that covers all needs nothing under it.
            if !(still && showsPicture) || !picture {
                ItemAmbientBackground(item: item).transition(.identity)
            }
            if picture {
                ZStack {
                    ForEach(layers) { layer in
                        LampLayer(
                            image: layer.image, isPicture: layer.isPicture, seconds: layer.seconds, side: layer.side,
                            arrived: layer.arrived
                        )
                    }
                    if let art {
                        LampShadeView(page: page)
                        // Without a picture the words stand beside a poster,
                        // further right than the shade is dark.
                        if art.sharp == nil, page != .home { V2.palette.bg.opacity(0.5) }
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.26), value: picture)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear(perform: showReady)
        .onDisappear(perform: letGo)
        .task(id: art) { await change(to: art) }
        .task(id: near) {
            // First the picture of the page itself, then the steps from it.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await LightStore.shared.prepare(near)
        }
    }

    /// What is prepared already is there at once: no dark frame between a
    /// card and its page.
    private func showReady() {
        guard shownArt == nil, let art else { return }
        if let ready = LightStore.shared.readySharp(art) {
            put(ready, of: art, isPicture: true, seconds: 0)
        } else if let soft = LightStore.shared.readySoft(art), !reduceTransparency {
            put(soft, of: art, isPicture: false, seconds: 0)
        }
    }

    /// A page nobody sees keeps no full-screen picture.
    private func letGo() {
        layers = []
        still = false
        shownArt = nil
        wanted = nil
    }

    private func change(to art: LightArt?) async {
        let side = LampPace.side(from: lastPlace, to: place)
        lastPlace = place
        let store = LightStore.shared
        if art == shownArt, art == nil || showsPicture { return }
        let walking = LampPace.isWalk(since: lastStep, now: Date())
        lastStep = Date()
        wanted = art
        guard let art else { return put(nil, of: nil, isPicture: false, seconds: LampPace.colour) }

        if !walking, let ready = await store.sharp(art, within: LampPace.patience) {
            guard !Task.isCancelled else { return }
            return put(ready, of: art, isPicture: true, seconds: LampPace.picture, side: side)
        }
        guard !Task.isCancelled else { return }
        if art != shownArt {
            await colour(of: art, side: side)
            guard !Task.isCancelled else { return }
        }
        if walking { try? await Task.sleep(for: LampPace.rest) }
        // The network may come back later (as for a card, BUG-807).
        var pauses = CachedImageLoader.pauses[...]
        while !Task.isCancelled, !store.hasNoSharp(art) {
            if let ready = await store.sharp(art) {
                guard !Task.isCancelled else { return }
                return put(ready, of: art, isPicture: true, seconds: LampPace.picture)
            }
            guard let pause = pauses.first else { return }
            if pauses.count > 1 { pauses.removeFirst() }
            try? await Task.sleep(for: pause)
        }
    }

    /// The light of the film; while it is still on its way the one before
    /// goes: it is about another film.
    private func colour(of art: LightArt, side: Double) async {
        guard !reduceTransparency else { return put(nil, of: art, isPicture: false, seconds: LampPace.colour) }
        let late = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, wanted == art, shownArt != art else { return }
            put(nil, of: nil, isPicture: false, seconds: LampPace.colour)
        }
        let soft = await LightStore.shared.soft(art)
        late.cancel()
        guard !Task.isCancelled else { return }
        put(soft, of: art, isPicture: false, seconds: LampPace.colour, side: side)
    }

    private func put(_ image: UIImage?, of art: LightArt?, isPicture: Bool, seconds: Double, side: Double = 0) {
        shownArt = art
        // In a fast walk the lowest is covered by those above it.
        if layers.count >= Self.most { layers.removeFirst() }
        let layer = Layer(image: image, isPicture: isPicture, seconds: seconds, side: side)
        layers.append(layer)
        still = seconds == 0
        if seconds == 0 { return layers = [layer] }
        Task {
            try? await Task.sleep(for: .seconds(seconds + 0.05))
            guard let index = layers.firstIndex(where: { $0.id == layer.id }) else { return }
            layers.removeFirst(index)
            layers[0].arrived = true
            if layers.count == 1 { still = true }
        }
    }
}

/// One picture or light coming up over what was there; without an image, the
/// room.
private struct LampLayer: View {
    let image: UIImage?
    let isPicture: Bool
    let seconds: Double
    let side: Double
    @State private var on: Bool
    @State private var settled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(image: UIImage?, isPicture: Bool, seconds: Double, side: Double, arrived: Bool) {
        self.image = image
        self.isPicture = isPicture
        self.seconds = seconds
        self.side = side
        _on = State(initialValue: arrived)
        _settled = State(initialValue: arrived)
    }

    private var moves: Bool { seconds > 0 && !reduceMotion && image != nil }

    private var scale: Double {
        guard moves else { return 1 }
        return isPicture ? (settled ? 1 : LampPace.scale) : LampPace.driftScale
    }

    private var shift: Double {
        guard moves else { return 0 }
        if isPicture { return settled ? 0 : side * LampPace.shift }
        return (settled ? -0.5 : 0.5) * (side < 0 ? -1 : 1) * LampPace.driftShift
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                V2.palette.bg
            }
        }
        .scaleEffect(scale)
        .offset(x: shift)
        .opacity(on || seconds == 0 ? 1 : 0)
        .onAppear {
            guard seconds > 0, !on else { return }
            withAnimation(.easeInOut(duration: seconds)) { on = true }
            withAnimation(isPicture ? .timingCurve(0.16, 1, 0.3, 1, duration: LampPace.settle)
                : .easeOut(duration: LampPace.drift)) { settled = true }
        }
    }
}
