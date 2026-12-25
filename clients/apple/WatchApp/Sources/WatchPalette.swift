// SPDX-License-Identifier: MPL-2.0
// EXT-002: the colours of the project on the watch, read from the palette
// file (design/tokens/palettes/onyx.tokens.json) as RedesignPalette does on
// the Apple TV. The background is the black of watchOS.
import SwiftUI

struct WatchPalette {
    let text: Color
    let accent: Color
    /// The label on the accent.
    let onAccent: Color
    let muted: Color
    let danger: Color

    /// A tile without its picture and other plain cards on black.
    static let tile = Color.white.opacity(0.11)
    /// Second buttons; also on a picture, so it is not see-through.
    static let soft = Color(.sRGB, red: 0.23, green: 0.23, blue: 0.25, opacity: 0.88)
    /// The rest of a line of progress.
    static let track = Color.white.opacity(0.27)

    static let current = load()

    private static func load() -> WatchPalette {
        let url = Bundle.main.url(forResource: "onyx.tokens", withExtension: "json")
        let data = url.flatMap { try? Data(contentsOf: $0) } ?? Data()
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        func color(_ group: String, _ role: String, or fallback: Color) -> Color {
            guard let roles = root?[group] as? [String: Any], let token = roles[role] as? [String: Any],
                  let value = token["$value"] as? [String: Any],
                  let c = value["components"] as? [Double], c.count >= 3
            else { return fallback }
            return Color(.sRGB, red: c[0], green: c[1], blue: c[2])
        }
        return WatchPalette(
            text: color("text", "primary", or: .white),
            accent: color("accent", "default", or: .white), onAccent: color("bg", "base", or: .black),
            muted: color("text", "secondary", or: .secondary), danger: color("status", "danger", or: .red)
        )
    }
}
