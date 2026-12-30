// SPDX-License-Identifier: MPL-2.0
// TV-001: Home skeleton. TV-007: real rows from the core's library
// (Continue Watching with Up Next, recently added movies and shows) under a
// hero with the backdrop of the first item, darkened toward the rows.
// DSN-030 (v2): a glass plaque about the focused card over its picture.
// DSN-055: the light of the page is the picture of the focused film.
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var profiles: ProfileModel
    @StateObject private var dwell = FocusDwell()

    /// The item of the plaque and the backdrop: the focused card, else the
    /// hero; none where a note takes the place of the rows.
    private var shown: TVItem? { isEmpty ? nil : browse.home.shown(focused: dwell.shown) }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 36) {
                header
                content
            }
            .padding(.bottom, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .scrollTargetBehavior(TopOfPageBehavior())
        .background(LampBackground(item: shown, art: shown.flatMap(browse.light), page: .home))
        .task(id: browse.home.lead.map(\.id)) {
            await LightStore.shared.warm(browse.home.lead.prefix(12).compactMap(browse.light))
        }
    }

    /// Locked settings (a kid's profile) show their PIN pad first.
    private func openSources() {
        if profiles.settingsLocked {
            router.selection = .settings
        } else {
            router.open(.setup, in: .settings)
        }
    }

    private func startDemo() {
        Task { await browse.startDemo() }
    }

    private var isEmpty: Bool {
        switch browse.phase {
        case .loading: false
        case .failed: true
        case .ready: browse.home.isEmpty
        }
    }

    @ViewBuilder
    private var content: some View {
        switch browse.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        case let .failed(message):
            EmptyLibraryNote(
                title: String(localized: "The library could not be opened"),
                detail: message,
                id: "home-error"
            ) { reload() }
        case .ready where browse.home.isEmpty:
            EmptyLibraryNote(
                title: String(localized: "Your library is empty"),
                detail: String(localized: "Movies and shows appear here after a source is scanned."),
                id: "home-empty",
                openSources: openSources,
                openDemo: browse.demoOffered ? startDemo : nil
            ) { reload() }
        case .ready:
            rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        let home = browse.home
        if !home.continueWatching.isEmpty {
            CardRow(title: String(localized: "Continue Watching"), id: "row-continue", items: home.continueWatching) { item in
                WideCard(item: item, focus: focus("continue")) { open(item) }
            }
        }
        if !home.recentMovies.isEmpty {
            CardRow(title: String(localized: "Recently Added Movies"), id: "row-recent-movies", items: home.recentMovies) { item in
                PosterCard(item: item, focus: focus("movies")) { open(item) }
            }
        }
        if !home.recentShows.isEmpty {
            CardRow(title: String(localized: "Recently Added Shows"), id: "row-recent-shows", items: home.recentShows) { item in
                PosterCard(item: item, focus: focus("shows")) { open(item) }
            }
        }
        if browse.demo != nil { demoLine }
    }

    /// PKG-013: these are not the user's films, and the way back.
    private var demoLine: some View {
        HStack(spacing: 24) {
            Text("Demo library")
                .font(.body)
                .foregroundStyle(Theme.Color.textSecondary)
                .accessibilityIdentifier("demo-line")
            Button("Leave the demo") { Task { await browse.leaveDemo() } }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("demo-leave")
        }
        .focusSection()
    }

    private func focus(_ row: String) -> CardFocus {
        .from(dwell, row: row, around: CardLight.neighbour)
    }

    private func reload() {
        Task { await browse.load() }
    }

    private func open(_ item: TVItem) {
        router.open(.item(id: item.id))
    }

    /// The wordmark and, under it, the plaque of the focused item (or of
    /// what the user watches now). Not focusable: Down from the tab bar
    /// goes straight to the first card. No service lines here (BUG-101):
    /// the core version lives in Settings → About and Settings → Status.
    private var header: some View {
        ZStack(alignment: .topLeading) {
            Text("Kinolune")
                .font(.system(size: 44, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(AppTab.home.screenID)
            ZStack(alignment: .bottomLeading) {
                if let item = shown {
                    SelectionPlaque(item: item)
                        .id(item.id)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .animation(.easeInOut(duration: 0.25), value: shown?.id)
        }
        .padding(.top, Theme.safeVertical)
        // An empty library has no picture to make room for (DSN-045).
        .frame(height: (isEmpty ? 70 : 420) + Theme.safeVertical, alignment: .topLeading)
    }
}

/// Message instead of rows (empty library, database error), on a glass plaque.
struct EmptyLibraryNote: View {
    let title: String
    let detail: String
    let id: String
    /// Where the sources of the library are (DSN-045); nil: no button.
    var openSources: (() -> Void)?
    /// PKG-013: the demo library; nil: no button.
    var openDemo: (() -> Void)?
    let refresh: () -> Void
    @Namespace private var focusScope

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            // TV-008: files may be on their way.
            if openSources != nil { FillCard() }
            Text(title)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier(id)
            Text(detail)
                .font(.body)
                .foregroundStyle(Theme.Color.textSecondary)
                .frame(maxWidth: 1000, alignment: .leading)
            HStack(spacing: 24) {
                if let openSources {
                    Button("Add a source", action: openSources)
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .accessibilityIdentifier(id + "-sources")
                        .prefersDefaultFocus(in: focusScope)
                }
                if let openDemo {
                    Button("Try the demo", action: openDemo)
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .accessibilityIdentifier(id + "-demo")
                }
                Button("Refresh", action: refresh)
                    .buttonStyle(PillButtonStyle(kind: openSources == nil ? .primary : .secondary))
                    .accessibilityIdentifier(id + "-refresh")
            }
            .padding(.top, 8)
        }
        .focusScope(focusScope)
        .padding(48)
        .matte()
        .padding(.top, 40)
    }
}

#Preview {
    HomeView()
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(AppRouter())
}
