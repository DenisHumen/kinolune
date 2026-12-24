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
    @EnvironmentObject private var profiles: ProfileModel
    @StateObject private var dwell = FocusDwell()

    /// The item of the plaque and the backdrop: the focused card, else the
    /// hero; none where a note takes the place of the rows.
    private var shown: TVItem? { isEmpty ? nil : browse.home.shown(focused: dwell.shown) }

    var body: some View {
        ScrollViewReader { page in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 36) {
                    header.id(Self.top)
                    content { page.toTop(Self.top) }
                }
                .padding(.horizontal, Theme.safeHorizontal)
                .padding(.bottom, Theme.safeVertical)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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

    private static let top = "home-top"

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
    private func content(toTop: @escaping @MainActor () -> Void) -> some View {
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
            rows(toTop: toTop)
        }
    }

    @ViewBuilder
    private func rows(toTop: @escaping @MainActor () -> Void) -> some View {
        let home = browse.home
        let focus = CardFocus.from(dwell)
        // BUG-120: the first row keeps the top of the page (and the tab
        // bar) on screen, so Up goes to the tabs.
        let first = focus.onFocus(toTop)
        let moviesFirst = home.continueWatching.isEmpty
        let showsFirst = moviesFirst && home.recentMovies.isEmpty
        if !home.continueWatching.isEmpty {
            CardRow(title: String(localized: "Continue Watching"), id: "row-continue", items: home.continueWatching) { item in
                WideCard(item: item, focus: first) { open(item) }
            }
        }
        if !home.recentMovies.isEmpty {
            CardRow(title: String(localized: "Recently Added Movies"), id: "row-recent-movies", items: home.recentMovies) { item in
                PosterCard(item: item, focus: moviesFirst ? first : focus) { open(item) }
            }
        }
        if !home.recentShows.isEmpty {
            CardRow(title: String(localized: "Recently Added Shows"), id: "row-recent-shows", items: home.recentShows) { item in
                PosterCard(item: item, focus: showsFirst ? first : focus) { open(item) }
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
                            .init(color: Theme.Color.bgBase.opacity(0.85), location: 1),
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
                // BUG-133: the picture itself fades out into whatever is
                // behind it (the wash of the poster's colour): no seam.
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0),
                            .init(color: .black, location: 0.5),
                            .init(color: .clear, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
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
        .glass(.regular, cornerRadius: V2.panelRadius)
        .padding(.top, 40)
    }
}

#Preview {
    HomeView()
        .environmentObject(BrowseModel { FixtureLibrary() })
        .environmentObject(AppRouter())
}
