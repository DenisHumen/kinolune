// SPDX-License-Identifier: MPL-2.0
// TV-001: Home skeleton. TV-007: real rows from the core's library
// (Continue Watching with Up Next, recently added movies and shows) under a
// hero with the backdrop of the first item, darkened toward the rows.
// DSN-030 (v2): ambient background, a glass plaque about the focused card
// over its backdrop (poster wall + plaque), neighbours dim after 3 s.
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter
    @StateObject private var dwell = FocusDwell()

    /// The item of the plaque and the backdrop: the focused card, else the hero.
    private var shown: TVItem? { dwell.shown ?? browse.home.hero }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 36) {
                header
                content
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.bottom, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .top) {
            ZStack {
                HeroBackdrop(item: shown)
                    .id(shown?.backdropURL)
                    .transition(.opacity)
            }
            .animation(.easeInOut(duration: 0.6), value: shown?.backdropURL)
        }
        .background(ItemAmbientBackground(item: shown))
    }

    @ViewBuilder
    private var content: some View {
        switch browse.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        case let .failed(message):
            EmptyLibraryNote(
                title: "The library could not be opened",
                detail: message,
                id: "home-error"
            ) { reload() }
        case .ready where browse.home.isEmpty:
            EmptyLibraryNote(
                title: "Your library is empty",
                detail: "Movies and shows appear here after a source is scanned.",
                id: "home-empty"
            ) { reload() }
        case .ready:
            rows
        }
    }

    @ViewBuilder
    private var rows: some View {
        let home = browse.home
        let focus = CardFocus.from(dwell)
        if !home.continueWatching.isEmpty {
            CardRow(title: "Continue Watching", id: "row-continue", items: home.continueWatching) { item in
                WideCard(item: item, focus: focus) { open(item) }
            }
        }
        if !home.recentMovies.isEmpty {
            CardRow(title: "Recently Added Movies", id: "row-recent-movies", items: home.recentMovies) { item in
                PosterCard(item: item, focus: focus) { open(item) }
            }
        }
        if !home.recentShows.isEmpty {
            CardRow(title: "Recently Added Shows", id: "row-recent-shows", items: home.recentShows) { item in
                PosterCard(item: item, focus: focus) { open(item) }
            }
        }
    }

    private func reload() {
        Task { await browse.load() }
    }

    private func open(_ item: TVItem) {
        router.open(.item(id: item.id))
    }

    /// The wordmark and, under it, the plaque of the focused item (or of
    /// what the user watches now). Not focusable: Down from the tab bar
    /// goes straight to the first card.
    private var header: some View {
        ZStack(alignment: .topLeading) {
            HStack(alignment: .firstTextBaseline, spacing: 24) {
                Text("Kinolune")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                    .accessibilityIdentifier(AppTab.home.screenID)
                Text(BuildInfo.summary)
                    .font(.caption)
                    .foregroundStyle(V2.palette.textFaint)
                    .accessibilityIdentifier("core-version")
            }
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
        .frame(height: 580 + Theme.safeVertical, alignment: .topLeading)
    }
}

/// Full-width backdrop behind the top of a screen, darkened toward the
/// content so text and focused cards stay readable.
struct HeroBackdrop: View {
    let item: TVItem?
    var height: CGFloat = 760

    var body: some View {
        if let url = item?.backdropURL {
            ArtworkImage(url: url, placeholderIcon: item?.placeholderIcon ?? .movie)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: Theme.Color.bgBase.opacity(0.35), location: 0),
                            .init(color: Theme.Color.bgBase.opacity(0.75), location: 0.55),
                            .init(color: Theme.Color.bgBase, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                }
                .overlay {
                    LinearGradient(
                        colors: [Theme.Color.bgBase.opacity(0.8), .clear],
                        startPoint: .leading, endPoint: .center
                    )
                }
                .ignoresSafeArea()
                .accessibilityHidden(true)
        }
    }
}

/// Message instead of rows (empty library, database error), on a glass plaque.
struct EmptyLibraryNote: View {
    let title: String
    let detail: String
    let id: String
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier(id)
            Text(detail)
                .font(.body)
                .foregroundStyle(Theme.Color.textSecondary)
                .frame(maxWidth: 1000, alignment: .leading)
            Button("Refresh", action: refresh)
                .buttonStyle(PillButtonStyle(kind: .primary))
                .accessibilityIdentifier(id + "-refresh")
                .padding(.top, 8)
        }
        .padding(48)
        .glass(.regular, cornerRadius: V2.panelRadius)
        .padding(.top, 40)
    }
}

#Preview {
    HomeView()
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(AppRouter())
}
