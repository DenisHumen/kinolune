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

    /// Name of the palette file the app uses now (owner 2026-11-26:
    /// tentative «Бордо и графит»).
    static let defaultName = "bordeaux-graphite"

    /// DSN-036: a hidden developer setting to compare palettes on the TV —
    /// the user default (or launch argument) `-KinolunePalette <name>`, e.g.
    /// `graphite-silver` («Графит и серебро»). It does not change
    /// [defaultName]; an unknown name falls back to it.
    static let overrideKey = "KinolunePalette"

    /// Palette files bundled with the app (project.yml).
    static let bundledNames = ["bordeaux-graphite", "graphite-silver"]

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
        focusLabel: Theme.colors.focusLabel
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
        func color(_ path: String) -> Color? {
            var node: Any? = root
            for key in path.split(separator: ".") {
                node = (node as? [String: Any])?[String(key)]
            }
            guard let value = (node as? [String: Any])?["$value"] as? [String: Any],
                  let c = value["components"] as? [Double], c.count >= 3
            else { return nil }
            let alpha = value["alpha"] as? Double ?? 1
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
            var node: Any? = root
            for key in path.split(separator: ".") {
                node = (node as? [String: Any])?[String(key)]
            }
            guard let c = ((node as? [String: Any])?["$value"] as? [String: Any])?["components"] as? [Double],
                  c.count >= 3
            else { return nil }
            func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * lin(c[0]) + 0.7152 * lin(c[1]) + 0.0722 * lin(c[2])
        }
        func contrast(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
        var onAccent = f.onAccent
        if let la = luminance("accent.default"), contrast(1, la) < 3,
           let lb = luminance("bg.base"), let lt = luminance("text.primary") {
            onAccent = contrast(lb, la) >= contrast(lt, la) ? bg : text
        }
        return RedesignPalette(
            bg: bg,
            surface: surface,
            surfaceRaised: color("bg.elevated-2") ?? f.surfaceRaised,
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
            focusFill: color("focus.fill") ?? f.focusFill,
            focusLabel: color("focus.label") ?? f.focusLabel
        )
    }
}

// MARK: - Liquid glass

/// Material levels of the redesign (01 §4.6): thin for the OSD and chips,
/// regular for panels, thick for modal sheets.
enum GlassLevel {
    case thin, regular, thick

    var opacity: Double {
        switch self {
        case .thin: PaTokens.glassThinOpacity
        case .regular: PaTokens.glassRegularOpacity
        case .thick: PaTokens.glassThickOpacity
        }
    }
}

/// «Жидкое стекло» (palette-v2 «Требование 2»): the system blur, tinted
/// with the palette's surface at ~45–55 %, a 1 px edge, a soft highlight
/// at the top and a shadow. With «Reduce Transparency» it is the surface at
/// ~88 % without blur.
struct GlassBackground: ViewModifier {
    var level: GlassLevel = .regular
    var cornerRadius: CGFloat = 36
    var palette: RedesignPalette = .current
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        // DSN-030: on tvOS 26 the system's own Liquid Glass, tinted with the
        // palette's surface; older systems keep the material below.
        #if compiler(>=6.2)
        if #available(tvOS 26.0, *), !reduceTransparency {
            content
                .glassEffect(.regular.tint(palette.surface.opacity(level.opacity)), in: shape)
                .overlay { shape.strokeBorder(palette.edge, lineWidth: 1).allowsHitTesting(false) }
        } else {
            legacy(content, shape: shape)
        }
        #else
        legacy(content, shape: shape)
        #endif
    }

    private func legacy(_ content: Content, shape: RoundedRectangle) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(palette.surface.opacity(0.88))
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(palette.surface.opacity(level.opacity))
                        // Highlight at the top edge (inner sheen).
                        shape.fill(LinearGradient(
                            colors: [palette.text.opacity(0.10), .clear],
                            startPoint: .top, endPoint: .center
                        ))
                    }
                    shape.strokeBorder(palette.edge, lineWidth: 1)
                }
                .compositingGroup()
                .shadow(color: .black.opacity(0.35), radius: 30, y: 14)
            }
    }
}

extension View {
    func glass(_ level: GlassLevel = .regular, cornerRadius: CGFloat = 36) -> some View {
        modifier(GlassBackground(level: level, cornerRadius: cornerRadius))
    }
}
