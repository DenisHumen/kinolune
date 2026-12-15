// SPDX-License-Identifier: MPL-2.0
// The TV app's view of the design tokens. Values come from the generated
// design/tokens/generated/apple/Tokens.swift (DSN-003, `just design tokens`);
// nothing is copied by hand here. TV is always dark and uses the tv density.
// DSN-030: colour roles come from the v2 palette (RedesignPalette).
import SwiftUI

enum Theme {
    /// Colour roles: the TV app is always dark (01 §4.1).
    static let colors = PaColorScheme.dark
    /// Typography, grid and sizes of the 10-foot UI.
    static let density = PaDensity.tv

    /// Colour roles of the screens: the v2 palette (DSN-030, palette-v2.md,
    /// one file read by RedesignPalette), falling back to the dark theme.
    enum Color {
        private static let p = RedesignPalette.current
        static let bgBase = p.bg
        static let bgElevated = p.surface
        static let bgElevated2 = p.surfaceRaised
        static let textPrimary = p.text
        static let textSecondary = p.textMuted
        static let textTertiary = p.textFaint
        static let accent = p.accent
        static let accentText = p.accent2
        static let accentSubtle = p.accent.opacity(0.24)
    }

    /// TV safe area (`layout.safe-side`, `layout.safe-top`: 80 / 60 pt).
    static let safeHorizontal = density.layoutSafeSide
    static let safeVertical = density.layoutSafeTop
    /// Gap between cards in a row (`layout.gutter`).
    static let rowSpacing = density.layoutGutter
}
