// SPDX-License-Identifier: MPL-2.0
// TV-001: Home skeleton. TV-007: real rows from the core's library
// (Continue Watching with Up Next, recently added movies and shows) under a
// hero with the backdrop of the first item, darkened toward the rows.
import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 40) {
                header
                content
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.bottom, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .top) { HeroBackdrop(item: browse.home.hero) }
        .background(Theme.Color.bgBase.ignoresSafeArea())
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
        if !home.continueWatching.isEmpty {
            CardRow(title: "Continue Watching", id: "row-continue", items: home.continueWatching) { item in
                WideCard(item: item) { open(item) }
            }
        }
        if !home.recentMovies.isEmpty {
            CardRow(title: "Recently Added Movies", id: "row-recent-movies", items: home.recentMovies) { item in
                PosterCard(item: item) { open(item) }
            }
        }
        if !home.recentShows.isEmpty {
            CardRow(title: "Recently Added Shows", id: "row-recent-shows", items: home.recentShows) { item in
                PosterCard(item: item) { open(item) }
            }
        }
    }

    private func reload() {
        Task { await browse.load() }
    }

    private func open(_ item: TVItem) {
        router.open(.item(id: item.id))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Kinolune")
                .font(.system(size: 64, weight: .bold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier(AppTab.home.screenID)
            if let hero = browse.home.hero {
                Text(hero.cardTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.Color.textPrimary)
                    .lineLimit(1)
                if let subtitle = hero.kind == .episode ? hero.cardSubtitle : nil {
                    Text(subtitle)
                        .font(.headline)
                        .foregroundStyle(Theme.Color.textSecondary)
                }
                if let overview = hero.overview {
                    Text(overview)
                        .font(.body)
                        .foregroundStyle(Theme.Color.textSecondary)
                        .lineLimit(2)
                        .frame(maxWidth: 1100, alignment: .leading)
                }
            }
            Text(BuildInfo.summary)
                .font(.caption)
                .foregroundStyle(Theme.Color.textTertiary)
                .accessibilityIdentifier("core-version")
        }
        .padding(.top, Theme.safeVertical)
        .frame(minHeight: 360, alignment: .bottomLeading)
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

/// Message instead of rows (empty library, database error).
struct EmptyLibraryNote: View {
    let title: String
    let detail: String
    let id: String
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.Color.textPrimary)
                .accessibilityIdentifier(id)
            Text(detail)
                .font(.body)
                .foregroundStyle(Theme.Color.textSecondary)
                .frame(maxWidth: 1100, alignment: .leading)
            Button("Refresh", action: refresh)
                .accessibilityIdentifier(id + "-refresh")
        }
        .padding(.top, 40)
    }
}

#Preview {
    HomeView()
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(AppRouter())
}
