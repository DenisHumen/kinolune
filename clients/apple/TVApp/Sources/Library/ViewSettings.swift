// SPDX-License-Identifier: MPL-2.0
// TV-020: how the library looks to this profile — «Dim Watched» (UI-068) and
// «Watched at the End» (UI-069). The keys and the stored text are those of
// the Flutter app (`Preferences`), so a value means the same on every device
// of the profile; the core keeps the family's values (SYNC-021,
// `CoreLibraryBrowser.uiSettings`). Nothing here goes to our servers.
import SwiftUI

@MainActor
final class ViewSettings: ObservableObject {
    /// 'false' shows watched cards in full colour; absent = on.
    nonisolated static let dimWatchedKey = "library_dim_watched"
    /// 'true' lists fully watched titles last; absent = off.
    nonisolated static let watchedLastKey = "library_watched_last"

    @Published private(set) var dimWatched: Bool
    @Published private(set) var watchedLast: Bool

    private let defaults: UserDefaults

    init(defaults: UserDefaults = ViewSettings.defaultStore()) {
        self.defaults = defaults
        dimWatched = defaults.string(forKey: Self.dimWatchedKey) != "false"
        watchedLast = defaults.string(forKey: Self.watchedLastKey) == "true"
    }

    /// The app's preferences; UI tests on the fixture get a fresh store each
    /// launch.
    nonisolated static func defaultStore() -> UserDefaults {
        let fixture = "app.kinolune.tv.fixture.view"
        guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-fixture-") }),
              let store = UserDefaults(suiteName: fixture)
        else { return .standard }
        store.removePersistentDomain(forName: fixture)
        return store
    }

    /// The stored text of a change: the default is stored as "absent", as
    /// the other apps do.
    static func text(dimWatched on: Bool) -> String? { on ? nil : "false" }
    static func text(watchedLast on: Bool) -> String? { on ? "true" : nil }

    func set(_ key: String, _ text: String?) {
        if let text {
            defaults.set(text, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        switch key {
        case Self.dimWatchedKey: dimWatched = text != "false"
        case Self.watchedLastKey: watchedLast = text == "true"
        default: break
        }
    }

    /// Takes the family's values (nil text: the default). A value is taken
    /// once, when it is new here: without a family the TV cannot record its
    /// own change, and the old value must not undo it at every start.
    func apply(family values: [String: String?]) {
        for key in [Self.dimWatchedKey, Self.watchedLastKey] {
            guard let value = values[key], defaults.string(forKey: Self.seenKey(key)) != (value ?? "") else { continue }
            markSeen(key, value)
            set(key, value)
        }
    }

    /// This device's own change went to the family.
    func markSeen(_ key: String, _ text: String?) {
        defaults.set(text ?? "", forKey: Self.seenKey(key))
    }

    private static func seenKey(_ key: String) -> String { key + ".family" }
}

// MARK: - Watched cards

private struct DimWatchedKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// «Dim Watched» for the cards below.
    var dimWatched: Bool {
        get { self[DimWatchedKey.self] }
        set { self[DimWatchedKey.self] = newValue }
    }
}

/// Gives the cards the setting and follows its changes.
struct ViewSettingsScope: ViewModifier {
    @ObservedObject var settings: ViewSettings

    func body(content: Content) -> some View {
        content.environment(\.dimWatched, settings.dimWatched)
    }
}

/// The artwork of a watched card: less saturation and brightness (the values
/// of the Flutter app's `WatchedDim`), full colour while it has the focus.
private struct WatchedDim: ViewModifier {
    static let saturation = 0.45
    static let brightness = 0.72

    let watched: Bool
    let focused: Bool
    let around: Double
    @Environment(\.dimWatched) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let dim = watched && enabled && !focused
        content
            .saturation(dim ? Self.saturation : 1)
            .colorMultiply(Color(white: dim ? Self.brightness : 1))
            .overlay {
                Color.black.opacity(CardLight.veil(around, focused: focused, watchedDim: dim ? Self.brightness : 1))
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: dim)
            .animation(.easeOut(duration: 0.2), value: focused)
            .animation(.easeOut(duration: 0.2), value: around)
    }
}

/// «✓» in the corner of a watched card: colour is never the only sign. It
/// stays whatever the setting and is not dimmed.
private struct WatchedMark: View {
    var body: some View {
        PaIcon.check.image()
            .resizable()
            .frame(width: 24, height: 24)
            .foregroundStyle(V2.palette.text)
            .padding(9)
            .background(Circle().fill(V2.palette.bg.opacity(0.72)))
            .overlay(Circle().strokeBorder(V2.palette.edge, lineWidth: 1))
            .padding(12)
            .accessibilityHidden(true)
    }
}

extension View {
    /// The artwork of a card of a watched title: dimmed until focused, with
    /// the mark. `around` is the dark beside the lamp (`CardLight`).
    func watchedArtwork(_ watched: Bool, focused: Bool, around: Double = 0) -> some View {
        modifier(WatchedDim(watched: watched, focused: focused, around: around))
            .overlay(alignment: .topTrailing) {
                if watched { WatchedMark() }
            }
    }
}
