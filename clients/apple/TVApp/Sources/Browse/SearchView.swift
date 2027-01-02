// SPDX-License-Identifier: MPL-2.0
// TV-021: Search: the system field (keyboard, dictation, the iPhone as a
// keyboard) over the core's search: movies, shows and episodes as rows, as
// on Home. Before the first letter: the last searches of the profile.
import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter
    @EnvironmentObject private var profiles: ProfileModel
    @StateObject private var dwell = FocusDwell()

    @State private var text = ""
    /// What `results` belong to; nil while a search runs for the first time.
    @State private var searched: String?
    @State private var results = SearchResults()
    @State private var recent: [String] = []

    private var query: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var store: RecentSearches { RecentSearches(profile: profiles.active?.id ?? 0) }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 36) {
                if query.isEmpty {
                    start
                } else if !results.isEmpty {
                    rows
                } else if searched == query {
                    note(
                        title: String(localized: "Nothing found"),
                        detail: String(localized: "Check the spelling or try another word."),
                        id: "search-empty"
                    )
                }
            }
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .searchable(text: $text, prompt: Text("Movies, shows and episodes"))
        .accessibilityIdentifier(AppTab.search.screenID)
        .background(ItemAmbientBackground(item: dwell.shown))
        .onAppear { recent = store.all }
        .onChange(of: profiles.active?.id) { _, _ in
            // Another profile: nothing of the one before stays on screen.
            text = ""
            results = SearchResults()
            searched = nil
            recent = store.all
        }
        .task(id: query) { await search(query) }
        .modifier(AfterMediaAction { await search(query) })
    }

    private func search(_ query: String) async {
        guard !query.isEmpty else {
            results = SearchResults()
            searched = nil
            return
        }
        // Typing with a remote is slow: a short pause is enough.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let found = await browse.search(query)
        guard !Task.isCancelled else { return }
        results = found
        searched = query
    }

    @ViewBuilder
    private var rows: some View {
        if !results.movies.isEmpty {
            CardRow(title: String(localized: "Movies"), id: "search-movies", items: results.movies) { item in
                PosterCard(item: item, focus: focus("movies")) { open(item) }
            }
        }
        if !results.shows.isEmpty {
            CardRow(title: String(localized: "TV Shows"), id: "search-shows", items: results.shows) { item in
                PosterCard(item: item, focus: focus("shows")) { open(item) }
            }
        }
        if !results.episodes.isEmpty {
            CardRow(title: String(localized: "Episodes"), id: "search-episodes", items: results.episodes) { item in
                WideCard(item: item, focus: focus("episodes")) { open(item) }
            }
        }
    }

    private func focus(_ row: String) -> CardFocus {
        .from(dwell, row: row, around: dwell.lit ? CardLight.neighbour : 0)
    }

    @ViewBuilder
    private var start: some View {
        if recent.isEmpty {
            note(
                title: String(localized: "Search your library"),
                detail: String(localized: "Any language of the title works. Hold the microphone button to speak."),
                id: "search-start"
            )
        } else {
            Text("Recent Searches")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(V2.palette.text.opacity(0.9))
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array(recent.enumerated()), id: \.element) { index, words in
                    Button(words) { text = words }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("search-recent-\(index)")
                }
                Button("Clear") {
                    store.clear()
                    recent = []
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("search-recent-clear")
                .padding(.top, 12)
            }
            .focusSection()
        }
    }

    private func note(title: String, detail: String, id: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(id)
            Text(detail)
                .font(.body)
                .foregroundStyle(V2.palette.textMuted)
        }
        .padding(.top, 40)
    }

    private func open(_ item: TVItem) {
        store.add(query)
        recent = store.all
        router.open(.item(id: item.id))
    }
}

/// The last words a profile found something with; they stay on this TV.
struct RecentSearches {
    static let limit = 6

    let profile: Int64
    var defaults = UserDefaults.standard

    private var key: String { "tv.search.recent.\(profile)" }

    var all: [String] { defaults.stringArray(forKey: key) ?? [] }

    func add(_ words: String) {
        guard !words.isEmpty else { return }
        let rest = all.filter { $0.localizedCaseInsensitiveCompare(words) != .orderedSame }
        defaults.set(Array(([words] + rest).prefix(Self.limit)), forKey: key)
    }

    func clear() { defaults.removeObject(forKey: key) }
}
