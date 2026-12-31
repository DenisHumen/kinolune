// SPDX-License-Identifier: MPL-2.0
// TV-007: Movies and TV Shows: every item of the kind as a poster grid,
// by title (the order of the core). Select opens Detail.
// DSN-055: a wall of posters in an even room of the poster's tone; the name
// stands under the poster in focus.
import SwiftUI

struct LibraryGridView: View {
    let tab: AppTab
    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter
    @StateObject private var dwell = FocusDwell()

    private var items: [TVItem] { tab == .movies ? browse.movies : browse.shows }
    /// The poster focused last, as the list has it now.
    private var shown: TVItem? { items.current(dwell.shown) }

    private let columns = Array(
        repeating: GridItem(.fixed(PosterCard.width), spacing: Theme.rowSpacing, alignment: .top),
        count: 6
    )

    var body: some View {
        let focus = CardFocus.from(dwell, row: "grid", around: dwell.lit ? CardLight.wall : 0)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 34) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(tab.title)
                        .font(.system(size: 57, weight: .semibold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .accessibilityIdentifier(tab.screenID)
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .font(.system(size: 29))
                            .foregroundStyle(V2.palette.textMuted)
                            .accessibilityIdentifier("grid-count")
                    }
                }
                if browse.phase == .ready, items.isEmpty {
                    EmptyLibraryNote(
                        title: tab == .movies ? String(localized: "No movies yet") : String(localized: "No shows yet"),
                        detail: String(localized: "They appear here after a source is scanned."),
                        id: "grid-empty"
                    ) { Task { await browse.load() } }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                        ForEach(items) { item in
                            PosterCard(item: item, words: .wall, focus: focus) { router.open(.item(id: item.id)) }
                        }
                    }
                }
            }
            .padding(.bottom, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .scrollTargetBehavior(TopOfPageBehavior(reach: 100))
        .background(ItemAmbientBackground(item: shown))
    }
}
