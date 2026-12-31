// SPDX-License-Identifier: MPL-2.0
// TV-009: colour roles of the v2 redesign (docs/design/palette-v2.md); since
// DSN-030 every screen of the app is drawn with them (Theme.Color reads them). The palette is one file:
// design/tokens/palettes/<name>.tokens.json, bundled as a resource and read
// here, so moving or replacing it needs no code (palette-v2 «Требование 1»).
// Views use only the roles below; a missing or broken file falls back to
// the dark theme of the generated tokens (PaColorScheme.dark).
import Foundation
import SwiftUI

struct RedesignPalette: Equatable {
    /// Screen background (`bg.base`).
    var bg: Color
    /// Panels and glass (`bg.elevated`).
    var surface: Color
    /// A raised surface inside a panel (`bg.elevated-2`).
    var surfaceRaised: Color
    var text: Color
    var textMuted: Color
    var textFaint: Color
    var accent: Color
    var accentPressed: Color
    /// Label on the accent (`text.on-accent`).
    var onAccent: Color
    /// Second accent (`text.link`): labels like «4K HDR».
    var accent2: Color
    /// 1 px glass edge (`border.subtle`).
    var edge: Color
    var edgeStrong: Color
    var progressTrack: Color
    var focusFill: Color
    var focusLabel: Color
    /// The word of an error (`status.danger`); never a fill.
    var danger: Color

    /// Name of the palette file the app uses now (owner 2026-12-18:
    /// «Оникс», DSN-036).
    static let defaultName = "onyx"

    /// DSN-036: a hidden developer setting to compare palettes on the TV —
    /// the user default (or launch argument) `-KinolunePalette <name>`, e.g.
    /// `bordeaux-graphite` (the former №12). It does not change
    /// [defaultName]; an unknown name falls back to it.
    static let overrideKey = "KinolunePalette"

    /// Palette files bundled with the app (project.yml).
    static let bundledNames = ["onyx", "bordeaux-graphite", "graphite-silver"]

    /// The palette to use: the developer override if set, else [defaultName].
    static var selectedName: String {
        UserDefaults.standard.string(forKey: overrideKey) ?? defaultName
    }

    /// The bundled palette, read once.
    static let current: RedesignPalette =
        load(named: selectedName) ?? load(named: defaultName) ?? fallback

    /// The dark theme of the generated tokens.
    static let fallback = RedesignPalette(
        bg: Theme.colors.bgBase,
        surface: Theme.colors.bgElevated,
        surfaceRaised: Theme.colors.bgElevated2,
        text: Theme.colors.textPrimary,
        textMuted: Theme.colors.textSecondary,
        textFaint: Theme.colors.textTertiary,
        accent: PaTokens.accentDefault,
        accentPressed: PaTokens.accentPressed,
        onAccent: .white,
        accent2: Theme.colors.textLink,
        edge: Theme.colors.borderSubtle,
        edgeStrong: Theme.colors.borderStrong,
        progressTrack: Theme.colors.stateProgressTrack,
        focusFill: Theme.colors.focusFill,
        focusLabel: Theme.colors.focusLabel,
        danger: Theme.colors.statusDanger
    )

    /// Reads `<name>.tokens.json` from `bundle`.
    static func load(named name: String, bundle: Bundle = .main) -> RedesignPalette? {
        guard let url = bundle.url(forResource: name, withExtension: "tokens.json")
            ?? bundle.url(forResource: "\(name).tokens", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return nil }
        return parse(data)
    }

    /// The roles of a DTCG palette file (`bg.base`, `text.primary`, …).
    static func parse(_ data: Data) -> RedesignPalette? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func value(_ path: String) -> [String: Any]? {
            var node: Any? = root
            for key in path.split(separator: ".") {
                node = (node as? [String: Any])?[String(key)]
            }
            return (node as? [String: Any])?["$value"] as? [String: Any]
        }
        func parts(_ path: String) -> [Double]? {
            guard let c = value(path)?["components"] as? [Double], c.count >= 3 else { return nil }
            return c
        }
        func color(_ path: String) -> Color? {
            guard let c = parts(path) else { return nil }
            let alpha = value(path)?["alpha"] as? Double ?? 1
            return Color(.sRGB, red: c[0], green: c[1], blue: c[2], opacity: alpha)
        }
        guard let bg = color("bg.base"), let surface = color("bg.elevated"),
              let text = color("text.primary"), let accent = color("accent.default")
        else { return nil }
        let f = fallback
        // A palette file holds only base colours; the label on the accent is
        // derived like palette.derive.json does (`text.on-accent`): white
        // while it reads at least 3:1 (large TV labels), else the better of
        // bg and text — a light accent such as silver (DSN-036) gets the
        // graphite label.
        func luminance(_ path: String) -> Double? {
            guard let c = parts(path) else { return nil }
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
        }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        var onAccent = f.onAccent
        if let la = luminance("accent.default"), contrast(1, la) < 3,
           let lb = luminance("bg.base"), let lt = luminance("text.primary") {
            onAccent = contrast(lb, la) >= contrast(lt, la) ? bg : text
        }
        // A palette file without these roles gets them from its own colours,
        // as palette.derive.json does: the dark theme has another tint.
        func raised() -> Color? {
            guard let s = parts("bg.elevated"), let t = parts("text.primary") else { return nil }
            func mix(_ i: Int) -> Double { s[i] * 0.95 + t[i] * 0.05 }
            return Color(.sRGB, red: mix(0), green: mix(1), blue: mix(2), opacity: 1)
        }
        return RedesignPalette(
            bg: bg,
            surface: surface,
            surfaceRaised: color("bg.elevated-2") ?? raised() ?? f.surfaceRaised,
            text: text,
            textMuted: color("text.secondary") ?? f.textMuted,
            textFaint: color("text.tertiary") ?? f.textFaint,
            accent: accent,
            accentPressed: color("accent.pressed") ?? accent,
            onAccent: color("text.on-accent") ?? onAccent,
            accent2: color("text.link") ?? f.accent2,
            edge: color("border.subtle") ?? f.edge,
            edgeStrong: color("border.strong") ?? f.edgeStrong,
            progressTrack: color("state.progress-track") ?? f.progressTrack,
            focusFill: color("focus.fill") ?? text,
            focusLabel: color("focus.label") ?? bg,
            danger: color("status.danger") ?? f.danger
        )
    }
}

// MARK: - Glass and matte

/// How much of what is behind stays away from the text: `thick` is for long
/// text (the whole overview, a question over a film).
enum GlassLevel {
    case thin, regular, thick

    var veil: Double { self == .thick ? Look.thickVeil : Look.veil }
}

/// DSN-055: glass is only for what comes and goes over a picture — the
/// player, a notice, a question; panels of a page are `matte`. tvOS 26 draws
/// its own Liquid Glass over a veil of ours (the strength of a system tint is
/// not told); older systems get an even surface: a live blur over a film is
/// the dearest thing an Apple TV HD can draw. With «Reduce Transparency» or
/// «Increase Contrast» the panel is solid.
struct GlassBackground: ViewModifier {
    var level: GlassLevel = .regular
    var cornerRadius: CGFloat = Look.panelRadius
    var palette: RedesignPalette = .current
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var solid: Bool { reduceTransparency || contrast == .increased }

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.2)
        if #available(tvOS 26.0, *), Look.canGlass, !solid {
            content
                .background(shape.fill(palette.bg.opacity(level.veil)))
                .glassEffect(.regular, in: shape)
                .overlay {
                    shape.strokeBorder(palette.text.opacity(Look.glassEdge), lineWidth: 1).allowsHitTesting(false)
                }
        } else {
            flat(content, shape: shape)
        }
        #else
        flat(content, shape: shape)
        #endif
    }

    private func flat(_ content: Content, shape: RoundedRectangle) -> some View {
        content.background {
            ZStack {
                shape.fill(solid ? palette.bg : palette.surface.opacity(Look.flatVeil))
                shape.strokeBorder(
                    palette.text.opacity(solid ? Look.mainEdge : Look.glassEdge), lineWidth: solid ? 2 : 1
                )
            }
        }
    }
}

extension View {
    func glass(_ level: GlassLevel = .regular, cornerRadius: CGFloat = Look.panelRadius) -> some View {
        modifier(GlassBackground(level: level, cornerRadius: cornerRadius))
    }

    /// A panel of a page: an even surface, nothing behind it to see.
    func matte(cornerRadius: CGFloat = Look.panelRadius) -> some View {
        background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(V2.palette.surface))
    }
}
