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
    /// BUG-734: Settings → About: the privacy policy, the licences, one text.
    case privacy
    case licences
    case licence(id: String)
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

    /// Closes the full screens that belong to no page (Now Playing): a page
    /// opened under one would not be seen (BUG-261).
    var onReset: (() -> Void)?

    private let sound: (UISound) -> Void
    /// How many times each page was opened.
    private var visits: [AppRoute: Int] = [:]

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
        visits[route, default: 0] += 1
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

    /// Which opening of `route` is the last one, for ``close(_:in:visit:)``.
    func visit(of route: AppRoute) -> Int { visits[route, default: 0] }

    /// Closes `route` if it is still the top page of `tab` and was not
    /// opened anew since `visit`: work it started may end after the user has
    /// left it (BUG-261).
    func close(_ route: AppRoute, in tab: AppTab, visit: Int) {
        if stack(of: tab).last == route, visit == self.visit(of: route) { pop(in: tab) }
    }

    func popToRoot(in tab: AppTab? = nil) {
        paths[tab ?? selection] = []
    }

    /// TV-011: another profile sees another library: every tab back to its
    /// root, Home selected.
    func resetAll() {
        onReset?()
        paths = [:]
        selection = .home
    }
}
