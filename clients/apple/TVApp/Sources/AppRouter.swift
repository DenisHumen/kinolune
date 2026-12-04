// SPDX-License-Identifier: MPL-2.0
// TV-006: navigation skeleton of the tvOS app. One NavigationStack per
// top-level tab with its own path, so a section keeps its place when the
// user moves to another tab and back. Menu/Back pops the stack first and
// returns to the tab bar at the root (system behaviour of TabView).
import SwiftUI

/// Screens pushed inside a tab. Detail screens arrive with TV-007; the
/// routes exist now so sections can link to them.
enum AppRoute: Hashable {
    /// Detail of a library item (movie, show or episode).
    case item(id: String)
    /// A show's season.
    case season(showID: String, number: Int)
}

@MainActor
final class AppRouter: ObservableObject {
    @Published var selection: AppTab
    @Published private var paths: [AppTab: [AppRoute]] = [:]

    init(selection: AppTab = .home) {
        self.selection = selection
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
}
