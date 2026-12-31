// SPDX-License-Identifier: MPL-2.0
// DSN-055: one lamp. The picture that has the focus is at full brightness,
// with a rim of light and a shadow; what stands around it is darker
// (docs/design/tvos-glass-light.md, sections 3.2 and 3.3). It replaces the
// `.card` style of the system: that one draws a plate of its own and no rim.
import SwiftUI

/// A dark gap, a white line, the spectral edge: only on what has the focus.
struct LampRim: View {
    var radius: CGFloat
    /// `.circular` for faces.
    var corners: RoundedCornerStyle = .continuous
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let gap = PaTokens.focusRingGap
        let line: CGFloat = contrast == .increased ? 4 : PaTokens.focusRingWidth
        ZStack {
            ring(out: gap, width: gap, V2.palette.bg)
            ring(out: gap + line, width: line, V2.palette.text)
            if contrast != .increased {
                ring(out: gap + line + 2, width: 2, Look.spectrum)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func ring(out: CGFloat, width: CGFloat, _ style: some ShapeStyle) -> some View {
        RoundedRectangle(cornerRadius: radius + out, style: corners)
            .strokeBorder(style, lineWidth: width)
            .padding(-out)
    }
}

/// The look of every picture to press. The frame of the button stays the
/// same: the picture grows over it.
struct LampCardStyle: ButtonStyle {
    var radius: CGFloat = Look.cardRadius
    var scale: Double = PaTokens.focusScaleCard
    var corners: RoundedCornerStyle = .continuous

    static let poster = LampCardStyle(scale: PaTokens.focusScalePoster)

    static func round(size: CGFloat) -> LampCardStyle {
        LampCardStyle(radius: size / 2, scale: PaTokens.focusScalePoster, corners: .circular)
    }

    func makeBody(configuration: Configuration) -> some View {
        LampBody(configuration: configuration, radius: radius, scale: scale, corners: corners)
    }
}

private struct LampBody: View {
    let configuration: ButtonStyleConfiguration
    let radius: CGFloat
    let scale: Double
    let corners: RoundedCornerStyle
    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: corners)
        configuration.label
            .clipShape(shape)
            .background {
                // The shadow of a plain shape: that of a picture is redrawn
                // from its pixels on every frame.
                if focused {
                    shape.fill(.black).shadow(color: .black.opacity(0.55), radius: 25, y: 20)
                }
            }
            .overlay {
                if focused { LampRim(radius: radius, corners: corners).transition(.opacity) }
            }
            .scaleEffect(size)
            .animation(Look.focusMotion(focused: focused, reduced: reduceMotion), value: focused)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }

    private var size: Double {
        if reduceMotion { return 1 }
        if configuration.isPressed { return scale * PaTokens.focusScalePress }
        return focused ? scale : 1
    }
}

/// How dark a picture is beside the lamp: the share of black over it.
enum CardLight {
    /// Home and the episodes: a row beside the one that is lit.
    static let neighbour = 0.28
    /// The wall of posters: enough to see where the light is, and a watched
    /// poster still differs from the others (TV-020).
    static let wall = 0.12
    /// A row the focus has left, or that nobody has moved along for a while.
    static let far = 0.65

    /// `watchedDim` is the brightness a watched card already has (1: none):
    /// the two make one darkness, not the sum of both.
    static func veil(_ around: Double, focused: Bool, watchedDim: Double = 1) -> Double {
        guard !focused, around > 0 else { return 0 }
        return max(0, 1 - (1 - around) / watchedDim)
    }
}

/// A card is found by its row too: a film can stand in two rows of Home.
struct CardPlace: Hashable {
    let row: String
    let id: String
}

/// Which card of the page has the focus. The last focused item stays as
/// `shown` when the focus leaves the cards (the tab bar).
@MainActor
final class FocusDwell: ObservableObject {
    /// Moving on, a card may lose the focus before the next one gets it.
    static let handover: Duration = .milliseconds(80)

    /// The rest of the page is dark after the focus has stood for so long.
    static let rest: Duration = .seconds(PaTokens.focusIdleDimDelay)

    @Published private(set) var place: CardPlace?
    /// Where the focus was last, also when it has left the cards.
    @Published private(set) var last: CardPlace?
    @Published private(set) var shown: TVItem?
    /// The focus is on a card of this page.
    @Published private(set) var lit = false
    /// The focus has not moved for ``rest``.
    @Published private(set) var resting = false
    /// The last item of each row that had the focus.
    private(set) var lastInRow: [String: String] = [:]
    private var fading: Task<Void, Never>?
    private var waiting: Task<Void, Never>?

    /// The row with the focus.
    var litRow: String? { lit ? last?.row : nil }

    func changed(_ item: TVItem, row: String, focused: Bool) {
        let here = CardPlace(row: row, id: item.id)
        if focused {
            fading?.cancel()
            lastInRow[row] = item.id
            place = here
            last = here
            shown = item
            lit = true
            startRest()
        } else if place == here {
            place = nil
            waiting?.cancel()
            resting = false
            fading?.cancel()
            fading = Task { [weak self] in
                try? await Task.sleep(for: Self.handover)
                guard !Task.isCancelled else { return }
                self?.lit = false
            }
        }
    }

    private func startRest() {
        waiting?.cancel()
        if resting { resting = false }
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.rest)
            guard !Task.isCancelled else { return }
            self?.resting = true
        }
    }
}

/// What a row or a grid tells its cards: whom to report the focus to, and
/// how dark a card without it is.
struct CardFocus {
    var changed: @MainActor (TVItem, Bool) -> Void = { _, _ in }
    var around: Double = 0

    @MainActor
    static func from(_ dwell: FocusDwell, row: String, around: Double) -> CardFocus {
        CardFocus(changed: { dwell.changed($0, row: row, focused: $1) }, around: around)
    }
}

// MARK: - Pages without a FocusDwell

private struct LampLitKey: EnvironmentKey { static let defaultValue = false }
private struct LampReportKey: EnvironmentKey {
    static let defaultValue: @MainActor (Bool) -> Void = { _ in }
}

extension EnvironmentValues {
    /// A card of the page has the focus: the others are darker.
    fileprivate var lampLit: Bool {
        get { self[LampLitKey.self] }
        set { self[LampLitKey.self] = newValue }
    }

    fileprivate var lampReport: @MainActor (Bool) -> Void {
        get { self[LampReportKey.self] }
        set { self[LampReportKey.self] = newValue }
    }
}

extension View {
    /// The cards of this page (Music, streams) darken around the one in focus.
    func lampPage() -> some View { modifier(LampPage()) }

    /// The picture of such a card.
    func lampNeighbour(focused: Bool) -> some View { modifier(LampNeighbour(focused: focused)) }
}

private struct LampPage: ViewModifier {
    @State private var lit = false
    @State private var leaving: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .environment(\.lampLit, lit)
            .environment(\.lampReport) { focused in
                leaving?.cancel()
                if focused { return lit = true }
                // Between two cards the light does not go on and off.
                leaving = Task {
                    try? await Task.sleep(for: FocusDwell.handover)
                    if !Task.isCancelled { lit = false }
                }
            }
    }
}

private struct LampNeighbour: ViewModifier {
    let focused: Bool
    @Environment(\.lampLit) private var lit
    @Environment(\.lampReport) private var report

    func body(content: Content) -> some View {
        content
            .overlay { Color.black.opacity(CardLight.veil(lit ? CardLight.neighbour : 0, focused: focused)) }
            .animation(.easeOut(duration: 0.2), value: lit)
            .onChange(of: focused) { _, now in report(now) }
    }
}
