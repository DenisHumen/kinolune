// SPDX-License-Identifier: MPL-2.0
// TV-007: Movies and TV Shows: every item of the kind as a poster grid,
// by title (the order of the core). Select opens Detail.
import SwiftUI

struct LibraryGridView: View {
    let tab: AppTab
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter

    private var items: [TVItem] { tab == .movies ? browse.movies : browse.shows }

    private let columns = Array(
        repeating: GridItem(.fixed(PosterCard.width), spacing: Theme.rowSpacing, alignment: .top),
        count: 6
    )

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(tab.title)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .accessibilityIdentifier(tab.screenID)
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .font(.title3)
                            .foregroundStyle(Theme.Color.textTertiary)
                            .accessibilityIdentifier("grid-count")
                    }
                }
                if browse.phase == .ready, items.isEmpty {
                    EmptyLibraryNote(
                        title: tab == .movies ? "No movies yet" : "No shows yet",
                        detail: "They appear here after a source is scanned.",
                        id: "grid-empty"
                    ) { Task { await browse.load() } }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                        ForEach(items) { item in
                            PosterCard(item: item) { router.open(.item(id: item.id)) }
                        }
                    }
                    .padding(.vertical, 30)
                }
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .background(Theme.Color.bgBase.ignoresSafeArea())
    }
}
