// SPDX-License-Identifier: MPL-2.0
// TV-007: Movies and TV Shows: every item of the kind as a poster grid,
// by title (the order of the core). Select opens Detail.
// DSN-030 (v2): ambient background, a glass plaque about the focused poster
// above the wall (it scrolls away with the header), neighbours dim after 3 s.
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
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(tab.title)
                        .font(.system(size: 56, weight: .bold))
                        .foregroundStyle(Theme.Color.textPrimary)
                        .accessibilityIdentifier(tab.screenID)
                    if !items.isEmpty {
                        Text("\(items.count)")
                            .font(.title3)
                            .foregroundStyle(Theme.Color.textTertiary)
                            .accessibilityIdentifier("grid-count")
                    }
                }
                if !items.isEmpty {
                    // Room is kept for the plaque: the wall does not jump
                    // when the first poster takes the focus.
                    ZStack(alignment: .bottomLeading) {
                        if let item = shown ?? items.first {
                            SelectionPlaque(item: item, compact: true)
                                .id(item.id)
                                .transition(.opacity)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 250, alignment: .bottomLeading)
                    .animation(.easeInOut(duration: 0.25), value: shown?.id)
                }
                if browse.phase == .ready, items.isEmpty {
                    EmptyLibraryNote(
                        title: tab == .movies ? String(localized: "No movies yet") : String(localized: "No shows yet"),
                        detail: String(localized: "They appear here after a source is scanned."),
                        id: "grid-empty"
                    ) { Task { await browse.load() } }
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 48) {
                        ForEach(items) { item in
                            PosterCard(item: item, focus: focus) { router.open(.item(id: item.id)) }
                        }
                    }
                    .padding(.vertical, 30)
                }
            }
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .scrollTargetBehavior(TopOfPageBehavior())
        .background(ItemAmbientBackground(item: shown))
    }
}
