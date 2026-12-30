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

    init(read: @escaping @Sendable (URL) async -> Data?) {
        self.read = read
        softImages.countLimit = 24
        sharpImages.countLimit = 3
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

    func sharp(_ art: LightArt) async -> UIImage? {
        guard let url = art.sharp else { return nil }
        if let ready = readySharp(art) { return ready }
        guard let data = await read(url), !Task.isCancelled else { return nil }
        let image = await Task.detached(priority: .userInitiated) { self.makeSharp(data) }.value
        if let image { sharpImages.setObject(image, forKey: url as NSURL) }
        return image
    }

    /// The light of the first cards, one after another: a step of the focus
    /// then finds it ready.
    func warm(_ arts: [LightArt]) async {
        for art in arts where !Task.isCancelled { _ = await soft(art) }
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

/// The background of a page about a film: the even tone of its poster, its
/// soft light, the picture, the shade of the page. A walk along a row moves
/// only the soft light; the picture comes when the focus has stopped.
struct LampBackground: View {
    /// The item whose poster gives the tone.
    let item: TVItem?
    let art: LightArt?
    let page: LampShade.Page
    /// Off while the focus is below what the picture is about.
    var picture = true

    private struct Soft: Identifiable {
        let id = UUID()
        let image: UIImage?
        let seconds: Double
    }

    @State private var shownArt: LightArt?
    @State private var back: Soft?
    @State private var front: Soft?
    @State private var sharp: UIImage?
    @State private var sharpOn = false
    /// The picture covers all: nothing is drawn under it.
    @State private var settled = false
    @State private var lastStep = Date.distantPast
    @State private var fadeEnds = Date.distantPast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if !settled || !picture {
                ItemAmbientBackground(item: item).transition(.identity)
            }
            if picture {
                ZStack {
                    if !settled, !reduceTransparency {
                        if let back { SoftLight(image: back.image, seconds: 0).id(back.id) }
                        if let front { SoftLight(image: front.image, seconds: front.seconds).id(front.id) }
                    }
                    if let sharp {
                        Image(uiImage: sharp).resizable().opacity(sharpOn ? 1 : 0)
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
    }

    /// What is prepared already is there at once: no dark frame between a
    /// card and its page.
    private func showReady() {
        guard shownArt == nil, let art else { return }
        if let soft = LightStore.shared.readySoft(art) {
            shownArt = art
            front = Soft(image: soft, seconds: 0)
        }
        if let ready = LightStore.shared.readySharp(art) {
            shownArt = art
            sharp = ready
            sharpOn = true
            settled = true
        }
    }

    /// A page nobody sees keeps no full-screen picture.
    private func letGo() {
        settled = false
        sharpOn = false
        sharp = nil
        back = nil
        front = nil
        shownArt = nil
    }

    private func change(to art: LightArt?) async {
        if art == shownArt, art == nil || sharpOn { return }
        let walking = Date().timeIntervalSince(lastStep) < 0.35
        lastStep = Date()
        if art != shownArt {
            settled = false
            withAnimation(.easeOut(duration: 0.14)) { sharpOn = false }
            await fadeEnd()
            guard !Task.isCancelled else { return }
            guard let art else { return show(nil, for: nil, seconds: 0.26) }
            // Still on its way: the light of another film does not stay.
            if LightStore.shared.readySoft(art) == nil { show(nil, for: nil, seconds: 0.26) }
            let next = await LightStore.shared.soft(art)
            guard !Task.isCancelled else { return }
            await fadeEnd()
            guard !Task.isCancelled else { return }
            show(next, for: art, seconds: walking ? 0.5 : 0.26)
        }
        guard let art else { return }
        try? await Task.sleep(for: .milliseconds(350))
        await fadeEnd()
        guard !Task.isCancelled else { return }
        back = nil
        guard let ready = await LightStore.shared.sharp(art), !Task.isCancelled else { return }
        sharp = ready
        withAnimation(.easeInOut(duration: 0.22)) { sharpOn = true }
        try? await Task.sleep(for: .milliseconds(260))
        if !Task.isCancelled { settled = true }
    }

    private func show(_ image: UIImage?, for art: LightArt?, seconds: Double) {
        shownArt = art
        back = front
        front = Soft(image: image, seconds: seconds)
        fadeEnds = Date().addingTimeInterval(seconds)
    }

    /// A change that has begun is not cut short.
    private func fadeEnd() async {
        let left = fadeEnds.timeIntervalSinceNow
        if left > 0 { try? await Task.sleep(for: .seconds(left)) }
    }
}

/// One light coming up over the one before; without a picture, the room.
private struct SoftLight: View {
    let image: UIImage?
    let seconds: Double
    @State private var on = false

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable()
            } else {
                V2.palette.bg
            }
        }
        .opacity(on || seconds == 0 ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: seconds)) { on = true } }
    }
}
