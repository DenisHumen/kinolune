// SPDX-License-Identifier: MPL-2.0
// DSN-055: one look for everything that is a word to press — pills, tabs,
// options, round buttons, rows of choices, keys of the PIN pad
// (docs/design/tvos-glass-light.md, section 3.4). White means focus and
// nothing else: at rest a word is matte, so the lit thing is the only one.
import SwiftUI

/// Draws the label of a button; the styles below only choose the shape.
struct WordBody: View {
    enum Form {
        case capsule
        case circle(CGFloat)
        case block(CGFloat)
    }

    let configuration: ButtonStyleConfiguration
    var form: Form = .capsule
    /// Room around the label, inside the fill.
    var side: CGFloat = 0
    var vertical: CGFloat = 0
    var scale: Double = PaTokens.focusScaleButton
    /// Chosen, turned on: told apart without the focus.
    var selected = false
    /// The main action of the page: an edge at rest, no fill.
    var main = false

    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    private static let rim: CGFloat = 2

    var body: some View {
        let p = V2.palette
        label
            .foregroundStyle(focused ? p.focusLabel : p.text)
            .background {
                ZStack {
                    if focused {
                        shape().fill(p.focusFill)
                            .shadow(color: .black.opacity(0.45), radius: 20, y: 10)
                    } else {
                        shape().fill(p.surfaceRaised)
                        if selected { shape().fill(p.text.opacity(Look.selectedFill)) }
                        if main { shape().strokeBorder(p.text.opacity(Look.mainEdge), lineWidth: Self.rim) }
                    }
                }
            }
            .overlay {
                if focused, isCapsule, contrast != .increased {
                    shape(grown: Self.rim)
                        .strokeBorder(Look.spectrum, lineWidth: Self.rim)
                        .padding(-Self.rim)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(size)
            .animation(Look.focusMotion(focused: focused, reduced: reduceMotion), value: focused)
            .animation(.easeOut(duration: PaTokens.motionPress.duration), value: configuration.isPressed)
    }

    @ViewBuilder
    private var label: some View {
        let padded = configuration.label.padding(.horizontal, side).padding(.vertical, vertical)
        switch form {
        case .capsule: padded.frame(minHeight: Look.targetHeight)
        case let .circle(size): padded.frame(width: size, height: size)
        case .block: padded
        }
    }

    private var isCapsule: Bool {
        if case .capsule = form { return true }
        return false
    }

    private var size: Double {
        if reduceMotion { return 1 }
        let grown = focused ? scale : 1
        return configuration.isPressed ? grown * PaTokens.focusScalePress : grown
    }

    private func shape(grown: CGFloat = 0) -> RoundedRectangle {
        switch form {
        // A radius over half of the height is cut to it.
        case .capsule, .circle: RoundedRectangle(cornerRadius: 999, style: .circular)
        case let .block(radius): RoundedRectangle(cornerRadius: radius + grown, style: .continuous)
        }
    }
}

/// A pill: `.primary` is the main action of the page, `.secondary` the rest.
struct PillButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary }
    var kind: Kind = .secondary

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, side: 40, main: kind == .primary)
            .font(.system(size: 31, weight: .medium))
    }
}

/// A tab: of the player's sheet, or a season.
struct TabChipStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, side: 34, selected: selected)
            .font(.system(size: 31, weight: .medium))
    }
}

/// An option of the player's sheet; its label shows the check mark.
struct OptionChipStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, side: 30, selected: selected)
            .font(.system(size: 29, weight: .medium))
    }
}

/// A pill of a row of sections (Music, the kind of a new source).
struct SectionPillStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, side: 30, selected: selected)
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 29, weight: .medium))
    }
}

/// A round button of a player: `on` shows a mode that is turned on.
struct RoundControlStyle: ButtonStyle {
    let size: CGFloat
    let on: Bool

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, form: .circle(size), scale: PaTokens.focusScalePoster, selected: on)
    }
}

/// A row of a list of choices.
struct ChoiceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        WordBody(
            configuration: configuration, form: .block(Look.cardRadius),
            side: 24, vertical: 16, scale: PaTokens.focusScaleIdleBoost
        )
    }
}

/// A key of the PIN pad; `action` is OK.
struct PinKeyStyle: ButtonStyle {
    var action = false

    func makeBody(configuration: Configuration) -> some View {
        WordBody(configuration: configuration, form: .block(Look.rowRadius), main: action)
    }
}
