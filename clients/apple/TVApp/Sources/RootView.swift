// SPDX-License-Identifier: MPL-2.0
// TV-001, TV-006: top tab bar (tvOS style) with one screen per section,
// each in its own NavigationStack (AppRouter). Navigation is the system
// focus engine: swipe left/right in the tab bar, down into the content,
// Menu/Back pops the section's stack and then returns to the tab bar.
// TV-007: Home, Movies and TV Shows read the core's library (BrowseModel).
// UI-065: interface sounds (UISounds) on focus moves, Select, tabs, Back.
import SwiftUI

struct RootView: View {
    @StateObject private var router = AppRouter()
    @StateObject private var library = LibraryModel()
    @StateObject private var browse = BrowseModel()

    var body: some View {
        TabView(selection: $router.selection) {
            ForEach(AppTab.allCases) { tab in
                NavigationStack(path: router.path(for: tab)) {
                    screen(for: tab)
                        .navigationDestination(for: AppRoute.self) { RouteView(route: $0) }
                }
                .tabItem { Text(tab.title) }
                .tag(tab)
            }
        }
        .background(Theme.Color.bgBase.ignoresSafeArea())
        // UI-065: soft interface sounds (focus, Select, tabs, Back).
        .background(SelectPressSound().allowsHitTesting(false))
        .onAppear { UISounds.shared.observeFocus() }
        .environmentObject(router)
        .environmentObject(library)
        .environmentObject(browse)
        .task { await library.start() }
        .task { await browse.load() }
    }

    @ViewBuilder
    private func screen(for tab: AppTab) -> some View {
        switch tab {
        case .home: HomeView()
        case .movies, .tvShows: LibraryGridView(tab: tab)
        case .settings: SettingsView()
        default: SectionPlaceholderView(tab: tab)
        }
    }
}

#Preview {
    RootView()
}
