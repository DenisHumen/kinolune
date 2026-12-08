// SPDX-License-Identifier: MPL-2.0
// DSN-030: building blocks of the v2 redesign on tvOS (docs/design/palette-v2.md,
// vision-v2.md). Every colour is a role of RedesignPalette (palette №12 is one
// file); the system focus engine keeps lift, shadow and parallax of the cards.
//  - AmbientBackground: the screen background, `bg` with two or three very
//    soft light spots of the accents (or of the poster on Detail) drifting
//    over 40–60 s; still with Reduce Motion.
//  - ArtworkTint: a muted colour of a poster for the light of Detail.
//  - PlaceholderArt: a calm gradient card when an item has no artwork.
//  - PillButtonStyle: the main action (accent) and the secondary ones (glass).
//  - FocusDwell + `dimmedUnlessFocused`: after 3 s on one card its neighbours
//    lose some colour (ease-in, 0.5 s), as the card rule of palette-v2 says.
//  - SelectionPlaque: the glass plaque about the focused item.
import CoreImage
import SwiftUI
import UIKit

enum V2 {
    static let palette = RedesignPalette.current

    /// Card rule of palette-v2: dwell before the neighbours dim, and how much.
    static let dwellDelay: Duration = .seconds(3)
    static let dimSaturation = 0.6
    static let dimBrightness = -0.12
    static let dimDuration = 0.5

    /// The made-up libraries of UI tests and CI screenshots (`-fixture-…`):
    /// the background holds still there. An endless animation keeps the app
    /// from going idle, which slows XCUITest and makes its focus checks flaky.
    static let stillBackground = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("-fixture-") }

    /// Corner radius of panels and plaques (one per role, palette-v2 «Требование 2»).
    static let panelRadius: CGFloat = 40
    static let artRadius: CGFloat = 18
}

// MARK: - Ambient background

/// Not a flat background: `bg` with soft spots of light, like a lamp on a
/// concrete wall. `tint` (Detail) replaces the main accent with the colour of
/// the poster. The spots drift slowly; Reduce Motion stops them.
struct AmbientBackground: View {
    var tint: Color?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift = false

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                p.bg
                spot(tint ?? p.accent, opacity: tint == nil ? 0.12 : 0.22, radius: w * 0.55)
                    .position(x: w * (drift ? 0.22 : 0.16), y: h * (drift ? 0.18 : 0.26))
                spot(p.accent2, opacity: 0.07, radius: w * 0.45)
                    .position(x: w * (drift ? 0.80 : 0.86), y: h * (drift ? 0.20 : 0.12))
                spot(tint ?? p.accent, opacity: tint == nil ? 0.06 : 0.12, radius: w * 0.6)
                    .position(x: w * (drift ? 0.62 : 0.56), y: h * (drift ? 1.0 : 0.92))
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(.easeInOut(duration: 0.8), value: tint)
        .onAppear {
            guard !reduceMotion, !V2.stillBackground else { return }
            withAnimation(.easeInOut(duration: 48).repeatForever(autoreverses: true)) { drift = true }
        }
    }

    private func spot(_ color: Color, opacity: Double, radius: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(
                colors: [color.opacity(opacity), color.opacity(opacity * 0.35), color.opacity(0)],
                center: .center, startRadius: 0, endRadius: radius
            ))
            .frame(width: radius * 2, height: radius * 2)
    }
}

/// The ambient background lit with the colour of an item's poster (Detail,
/// the focused card on Home); the palette's accent until it is known.
struct ItemAmbientBackground: View {
    let item: TVItem?
    @State private var tint: Color?

    var body: some View {
        AmbientBackground(tint: tint)
            .task(id: item?.id) {
                guard let item else { return }
                if let rgb = await ArtworkTint.shared.tint(for: item.posterURL ?? item.backdropURL) {
                    tint = rgb.color
                } else {
                    tint = item.paletteTint
                }
            }
    }
}

extension View {
    /// The v2 screen background (ambient light over `bg`).
    func v2Background(tint: Color? = nil) -> some View {
        background(AmbientBackground(tint: tint))
    }
}

// MARK: - Poster tint

/// A muted average colour of an image, for the light of Detail. Cached per
/// URL; nil when the image cannot be read (then the palette's accent is used).
actor ArtworkTint {
    static let shared = ArtworkTint()

    private var cache: [URL: RGB] = [:]
    private let context = CIContext(options: [.workingColorSpace: NSNull()])

    struct RGB: Sendable, Equatable {
        var r, g, b: Double
        var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
    }

    func tint(for url: URL?) async -> RGB? {
        guard let url else { return nil }
        if let hit = cache[url] { return hit }
        let data: Data?
        if url.isFileURL {
            data = try? Data(contentsOf: url)
        } else {
            data = try? await URLSession.shared.data(from: url).0
        }
        guard let data, let rgb = average(data) else { return nil }
        cache[url] = rgb
        return rgb
    }

    /// CIAreaAverage over the whole image, then lifted a little toward the
    /// palette's warmth so a grey poster does not give a dead light.
    private func average(_ data: Data) -> RGB? {
        guard let image = CIImage(data: data),
              let filter = CIFilter(name: "CIAreaAverage")
        else { return nil }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(cgRect: image.extent), forKey: kCIInputExtentKey)
        guard let output = filter.outputImage else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &px, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        let r = Double(px[0]) / 255, g = Double(px[1]) / 255, b = Double(px[2]) / 255
        // Keep the hue, cap the brightness: the light must stay quiet.
        let peak = max(r, g, b, 0.001)
        let scale = min(1, 0.75 / peak)
        return RGB(r: r * scale, g: g * scale, b: b * scale)
    }
}

extension TVItem {
    /// One of the palette's warm roles, stable per item: the colour of its
    /// placeholder art and the light of its Detail when it has no poster.
    var paletteTint: Color {
        let p = V2.palette
        let roles = [p.accent, p.accent2, p.accentPressed, p.textMuted]
        let hash = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return roles[hash % roles.count]
    }
}

// MARK: - Placeholder art

/// Art of an item without a poster or still: a dark surface with the light
/// of the item's tint from one corner and its title set large and quiet.
struct PlaceholderArt: View {
    let title: String?
    let tint: Color
    let icon: PaIcon

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            p.surface
            LinearGradient(
                colors: [tint.opacity(0.55), tint.opacity(0.12), .clear],
                startPoint: .topTrailing, endPoint: .bottomLeading
            )
            LinearGradient(colors: [.clear, p.bg.opacity(0.55)], startPoint: .center, endPoint: .bottom)
            if let title, !title.isEmpty {
                Text(title)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(p.text.opacity(0.85))
                    .lineLimit(3)
                    .minimumScaleFactor(0.6)
                    .padding(18)
            } else {
                icon.image()
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .foregroundStyle(p.textFaint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Buttons

/// A capsule button: `.primary` is the accent (Play), `.secondary` glass.
/// Focus lifts it (×1.08) with a soft shadow; Reduce Motion keeps the size
/// and shows the focus with colour only.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, kind: kind)
    }
}

private struct PillBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PillButtonStyle.Kind
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        configuration.label
            .font(.system(size: 30, weight: .semibold))
            .foregroundStyle(foreground)
            .padding(.horizontal, 44)
            .padding(.vertical, 20)
            .background { background }
            .scaleEffect(scale)
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: focused ? 24 : 0, y: focused ? 12 : 0)
            .opacity(enabled ? 1 : 0.45)
            .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.72), value: focused)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }

    private var scale: CGFloat {
        if reduceMotion { return 1 }
        if configuration.isPressed { return 0.97 }
        return focused ? 1.08 : 1
    }

    private var foreground: Color {
        switch kind {
        case .primary: p.onAccent
        case .secondary: focused ? p.focusLabel : p.text
        }
    }

    @ViewBuilder
    private var background: some View {
        switch kind {
        case .primary:
            Capsule().fill(focused ? p.accent : p.accent.opacity(0.82))
                .overlay(Capsule().strokeBorder(p.text.opacity(focused ? 0.35 : 0.12), lineWidth: 1))
        case .secondary:
            if focused {
                Capsule().fill(p.focusFill)
            } else {
                Color.clear.glass(.thin, cornerRadius: 999)
            }
        }
    }
}

/// A small glass label (year, length, genre, «4K HDR»).
struct FactChip: View {
    let text: String
    var accent = false

    var body: some View {
        Text(text)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(accent ? V2.palette.accent2 : V2.palette.text.opacity(0.9))
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .glass(.thin, cornerRadius: 999)
    }
}

// MARK: - Focus dwell

/// Which card has the focus and whether it has kept it for `V2.dwellDelay`.
/// The last focused item stays as `shown` when the focus leaves the cards
/// (the tab bar), so the plaque does not jump back.
@MainActor
final class FocusDwell: ObservableObject {
    @Published private(set) var focusedID: String?
    @Published private(set) var shown: TVItem?
    @Published private(set) var dwelling = false
    private var timer: Task<Void, Never>?

    func changed(_ item: TVItem, focused: Bool) {
        if focused {
            focusedID = item.id
            shown = item
            restart()
        } else if focusedID == item.id {
            focusedID = nil
            timer?.cancel()
            dwelling = false
        }
    }

    func isDimmed(_ id: String) -> Bool { dwelling && focusedID != nil && focusedID != id }

    private func restart() {
        timer?.cancel()
        dwelling = false
        timer = Task { [weak self] in
            try? await Task.sleep(for: V2.dwellDelay)
            guard !Task.isCancelled else { return }
            self?.dwelling = true
        }
    }
}

private struct DimModifier: ViewModifier {
    let dimmed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .saturation(dimmed ? V2.dimSaturation : 1)
            .brightness(dimmed ? V2.dimBrightness : 0)
            .animation(
                dimmed
                    ? .timingCurve(0.4, 0, 1, 1, duration: reduceMotion ? 0.15 : V2.dimDuration)
                    : .easeOut(duration: reduceMotion ? 0.15 : 0.3),
                value: dimmed
            )
    }
}

extension View {
    /// Neighbours of a card that has kept the focus for 3 s lose some colour.
    func dimmed(_ dimmed: Bool) -> some View { modifier(DimModifier(dimmed: dimmed)) }
}

// MARK: - Selection plaque

/// The plaque about the focused item (the «poster wall with an info plaque»
/// mood): kind and facts, title, a few lines of overview, progress.
struct SelectionPlaque: View {
    let item: TVItem
    var compact = false

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 16) {
            Text(facts)
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(p.accent2)
                .lineLimit(1)
            Text(item.cardTitle)
                .font(.system(size: compact ? 40 : 56, weight: .bold))
                .foregroundStyle(p.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let subtitle = item.kind == .episode ? item.cardSubtitle : nil {
                Text(subtitle)
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(p.textMuted)
                    .lineLimit(1)
            }
            if let overview = item.overview, !overview.isEmpty {
                Text(overview)
                    .font(.system(size: 26))
                    .foregroundStyle(p.text.opacity(0.82))
                    .lineLimit(compact ? 2 : 3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let progress = item.progress, progress > 0, !item.watched {
                HStack(spacing: 16) {
                    ProgressBar(progress: progress)
                        .frame(width: 240)
                        .clipShape(Capsule())
                    Text("\(Int(progress * 100))% watched")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(p.textMuted)
                }
            }
        }
        .padding(.horizontal, 44)
        .padding(.vertical, compact ? 26 : 36)
        .frame(maxWidth: compact ? 1300 : 980, alignment: .leading)
        .glass(.regular, cornerRadius: V2.panelRadius)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("selection-plaque")
    }

    private var facts: String {
        var parts: [String] = []
        switch item.kind {
        case .movie: parts.append("Movie")
        case .show: parts.append("Show")
        case .episode: if let label = item.episodeLabel { parts.append(label) }
        case .track: break
        }
        if let year = item.year { parts.append(String(year)) }
        if let minutes = item.minutes { parts.append("\(minutes) min") }
        if item.upNext { parts.append("Up Next") }
        if item.watched { parts.append("Watched") }
        return parts.joined(separator: " · ")
    }
}
