// SPDX-License-Identifier: MPL-2.0
// TV-006: navigation skeleton of the tvOS app. One NavigationStack per
// top-level tab with its own path, so a section keeps its place when the
// user moves to another tab and back. Menu/Back pops the stack first and
// returns to the tab bar at the root (system behaviour of TabView).
import PACore
import SwiftUI

/// Screens pushed inside a tab. Detail screens arrive with TV-007; the
/// routes exist now so sections can link to them.
enum AppRoute: Hashable {
    /// Detail of a library item (movie, show or episode).
    case item(id: String)
    /// A show's season.
    case season(showID: String, number: Int)
    /// TV-011: Settings → Status («Состояние»).
    case status
    /// TV-008, TV-009: Settings → Sources (state and passwords).
    case sources
    /// SYNC-023: the Kinolune+ account.
    case account
    /// TV-008: filling an empty library.
    case setup
    case addSource
    /// TV-013: Music.
    case album(key: String)
    case artist(key: String)
    case mix(key: String)
    case playlist(id: Int64)
    /// TV-012: Twitch.
    case twitchChannel(TwitchChannel)
    case twitchSearch
}

@MainActor
final class AppRouter: ObservableObject {
    /// UI-065: another tab is a page change.
    @Published var selection: AppTab {
        didSet { if selection != oldValue { sound(.page) } }
    }

    /// UI-065: a screen pushed is a select, one popped (Menu/Back) a back.
    @Published private var paths: [AppTab: [AppRoute]] = [:] {
        didSet {
            let before = oldValue.values.map(\.count).reduce(0, +)
            let after = paths.values.map(\.count).reduce(0, +)
            if after < before { sound(.back) } else if after > before { sound(.select) }
        }
    }

    private let sound: (UISound) -> Void

    init(selection: AppTab = .home, sound: ((UISound) -> Void)? = nil) {
        self.selection = selection
        self.sound = sound ?? { UISounds.shared.fire($0) }
    }

    /// Stack of `tab`, root first.
    func stack(of tab: AppTab) -> [AppRoute] { paths[tab] ?? [] }

    /// Binding for `NavigationStack(path:)` of `tab`.
    func path(for tab: AppTab) -> Binding<[AppRoute]> {
        Binding(
            get: { self.stack(of: tab) },
            set: { self.paths[tab] = $0 }
        )
    }

    /// Opens `route` in `tab` (default: the current tab) and selects that tab.
    func open(_ route: AppRoute, in tab: AppTab? = nil) {
        let target = tab ?? selection
        paths[target, default: []].append(route)
        selection = target
    }

    /// Back one screen in `tab`; false at the root.
    @discardableResult
    func pop(in tab: AppTab? = nil) -> Bool {
        let target = tab ?? selection
        guard var stack = paths[target], !stack.isEmpty else { return false }
        stack.removeLast()
        paths[target] = stack
        return true
    }

    func popToRoot(in tab: AppTab? = nil) {
        paths[tab ?? selection] = []
    }

    /// TV-011: another profile sees another library: every tab back to its
    /// root, Home selected.
    func resetAll() {
        paths = [:]
        selection = .home
    }
}
