// SPDX-License-Identifier: MPL-2.0
// EXT-005: the few shapes the screens share: one white main button, quiet
// second buttons, a press, a line of progress.
import SwiftUI
import WatchKit
import WatchRemoteKit

/// The one white button of a page.
struct MainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(WatchPalette.current.onAccent)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(WatchPalette.current.accent, in: Capsule())
            .contentShape(Capsule())
            .modifier(Pressed(on: configuration.isPressed))
    }
}

struct SoftButtonStyle: ButtonStyle {
    var height: CGFloat = 40

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .foregroundStyle(WatchPalette.current.text)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(WatchPalette.soft, in: Capsule())
            // A low button still takes a whole finger.
            .contentShape(Capsule().inset(by: min(0, (height - 44) / 2)))
            .modifier(Pressed(on: configuration.isPressed))
    }
}

/// A picture that is a button.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Pressed(on: configuration.isPressed))
    }
}

private struct Pressed: ViewModifier {
    let on: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(on ? 0.75 : 1)
            .scaleEffect(on && !reduceMotion ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: on)
    }
}

/// How far a film is, or the volume: 0 to 1.
struct Bar: View {
    let value: Double
    var height: CGFloat = 4

    var body: some View {
        Capsule()
            .fill(WatchPalette.track)
            .frame(height: height)
            .overlay {
                GeometryReader { box in
                    Capsule()
                        .fill(WatchPalette.current.accent)
                        .frame(width: box.size.width * min(1, max(0, value)))
                }
            }
            .clipShape(Capsule())
            .accessibilityHidden(true)
    }
}

/// Dark at the bottom, where the words are.
struct Shade: View {
    var body: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0.15),
                .init(color: .black.opacity(0.7), location: 0.55),
                .init(color: .black.opacity(0.92), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
}

extension View {
    /// Double tap of the fingers does what the main button does (watchOS 11).
    @ViewBuilder
    func mainAction(_ enabled: Bool = true) -> some View {
        if #available(watchOS 11.0, *) {
            handGestureShortcut(.primaryAction, isEnabled: enabled)
        } else {
            self
        }
    }
}

extension WatchDevice.Kind {
    var icon: String {
        switch self {
        case .phone: "iphone"
        case .tablet: "ipad"
        case .tv: "tv"
        case .desktop: "desktopcomputer"
        }
    }
}

extension WatchList {
    var icon: String {
        switch self {
        case .movies: "film"
        case .shows: "rectangle.stack"
        case .recent: "clock"
        case .favorites: "heart"
        }
    }

    var name: LocalizedStringKey {
        switch self {
        case .movies: "Movies"
        case .shows: "Shows"
        case .recent: "New"
        case .favorites: "Favorites"
        }
    }
}
