// SPDX-License-Identifier: MPL-2.0
// DSN-055: sizes of the «one lamp» look on Apple TV
// (docs/design/tvos-glass-light.md, section 3.1). Points of tvOS are the
// pixels of docs/design/tv-mode.md. Focus, spring and spectral values are
// design tokens (PaTokens); a screen has no numbers of its own for these.
import Metal
import SwiftUI

/// The word of an error with its sign: colour alone does not say it.
struct ErrorLine: View {
    let text: String
    /// The text itself has the identifier, as a plain `Text` had.
    let id: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
            Text(text).accessibilityIdentifier(id)
        }
        .foregroundStyle(V2.palette.danger)
    }
}

enum Look {
    // Corners.
    static let cardRadius: CGFloat = 16
    static let rowRadius: CGFloat = 24
    static let panelRadius: CGFloat = 32

    /// The least height of something to press.
    static let targetHeight: CGFloat = 66

    // Veil of the glass: text on it stays readable over a white picture.
    static let veil = 0.74
    static let thickVeil = 0.78
    /// Where the system has no glass, or for the player on an old box.
    static let flatVeil = 0.94

    /// tvOS 26 also runs on Apple TV HD and the first 4K: panels are even
    /// there, glass over a film is too much for them (A12 and later draw it).
    static let canGlass: Bool = {
        if ProcessInfo.processInfo.arguments.contains("-flat-panels") { return false }
        #if targetEnvironment(simulator)
            return true
        #else
            return MTLCreateSystemDefaultDevice()?.supportsFamily(.apple5) ?? false
        #endif
    }()

    /// A chosen thing that has no focus.
    static let selectedFill = 0.16
    /// The inner edge of the main button at rest.
    static let mainEdge = 0.28
    static let glassEdge = 0.12

    /// The spectral edge of light: cold, white, warm.
    static let spectrum = AngularGradient(
        colors: [
            PaTokens.spectralOuter, PaTokens.spectralCore, PaTokens.spectralInner,
            PaTokens.spectralCore, PaTokens.spectralOuter
        ],
        center: .center, angle: .degrees(-135)
    )

    /// The focus comes with a spring and leaves without one; with Reduce
    /// Motion both are a short fade.
    static func focusMotion(focused: Bool, reduced: Bool) -> Animation {
        if reduced { return .easeOut(duration: PaTokens.motionFocusOutDuration) }
        return focused
            ? .spring(response: PaTokens.motionFocusResponse, dampingFraction: PaTokens.motionFocusDamping)
            : .easeOut(duration: PaTokens.motionFocusOutDuration)
    }
}
