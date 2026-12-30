// SPDX-License-Identifier: MPL-2.0
// DSN-055: the ring means «OK starts the film at once»
// (docs/design/tvos-glass-light.md, section 3.7). One on a screen at most.
import SwiftUI

struct LightRing: View {
    static let line: CGFloat = 6
    static let whole: CGFloat = 3
    static let glyph: CGFloat = 28

    let size: CGFloat
    /// The share watched; nil or 0 is a film not started.
    var progress: Double?
    var icon = PaIcon.play
    var glyph = LightRing.glyph

    @Environment(\.isFocused) private var focused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// What the arc shows: nothing for a film not started.
    static func share(_ progress: Double?) -> Double? {
        guard let progress, progress > 0 else { return nil }
        // Something is always seen of a film just started.
        return min(1, max(0.02, progress))
    }

    var body: some View {
        let p = V2.palette
        ZStack {
            // The lens is dark on a white button too.
            Circle().fill(p.bg)
            if let share = Self.share(progress) {
                Circle().inset(by: Self.line / 2).stroke(p.text.opacity(0.22), lineWidth: Self.line)
                colours.mask {
                    Circle().inset(by: Self.line / 2)
                        .trim(from: 0, to: share)
                        .stroke(style: StrokeStyle(lineWidth: Self.line, lineCap: .round))
                        // From twelve o'clock.
                        .rotationEffect(.degrees(-90))
                }
            } else {
                colours.mask { Circle().strokeBorder(lineWidth: Self.whole) }
            }
            icon.image()
                .resizable()
                .frame(width: glyph, height: glyph)
                .foregroundStyle(p.text)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// The colours turn, the arc stands still.
    @ViewBuilder
    private var colours: some View {
        if contrast == .increased || reduceTransparency {
            V2.palette.text
        } else {
            Circle().fill(Look.spectrum)
                .rotationEffect(.degrees(focused && !reduceMotion ? 180 : 0))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.8), value: focused)
        }
    }
}

/// The button that starts the film: a ring and a word.
struct RingButtonStyle: ButtonStyle {
    static func height(compact: Bool) -> CGFloat { compact ? 80 : 96 }
    static func ring(compact: Bool) -> CGFloat { compact ? 60 : 72 }

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, main: true)
            .font(.system(size: 31, weight: .medium))
    }
}

struct RingLabel: View {
    let title: String
    var progress: Double?
    var compact = false

    var body: some View {
        let height = RingButtonStyle.height(compact: compact), ring = RingButtonStyle.ring(compact: compact)
        HStack(spacing: 22) {
            LightRing(size: ring, progress: progress)
            Text(title).lineLimit(1)
        }
        .padding(.leading, (height - ring) / 2)
        .padding(.trailing, 40)
        .frame(height: height)
    }
}
