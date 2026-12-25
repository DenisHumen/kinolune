// SPDX-License-Identifier: MPL-2.0
// EXT-005: a section: posters in two columns, nothing else.
import SwiftUI
import WatchRemoteKit

struct PosterGrid: View {
    let list: WatchList
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var router: Router
    @StateObject private var pages = Pages()
    @State private var started = false

    var body: some View {
        Group {
            if pages.isEmpty {
                StateMessage(icon: list.icon, text: Text("Nothing here yet"))
            } else if pages.items.isEmpty, case let .trouble(trouble) = pages.tail {
                StateMessage(trouble) { pages.next() }
            } else {
                grid
            }
        }
        .navigationTitle(list.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard !started else { return }
            started = true
            read()
        }
        .onChange(of: router.rereads) { read(keep: true) }
        .onChange(of: library.staleArt) { old, new in
            if pages.show(new.subtracting(old)) { read(keep: true) }
        }
        .onChange(of: pages.tail) { _, tail in
            if tail == .gone { router.gone(.list(list)) }
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 2), spacing: 6) {
                ForEach(pages.items) { card in
                    NavigationLink(value: Route.title(card)) { Poster(card: card) }
                        .buttonStyle(CardButtonStyle())
                        .onAppear { pages.shown(card) }
                }
            }
            PagesTail(pages: pages)
        }
        .scenePadding(.horizontal)
    }

    private func read(keep: Bool = false) {
        pages.start(single: list == .recent, keep: keep) { [library, list] offset in
            await library.list(list, offset: offset)
        }
    }
}

/// Real posters carry their title; only a tile without a picture shows it.
private struct Poster: View {
    let card: WatchCard

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                Art(card, .poster) {
                    Text(card.title)
                        .font(.footnote.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(WatchPalette.current.text)
                        .padding(9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(card.spoken))
            .accessibilityAddTraits(.isButton)
    }
}

/// The end of a list that comes in pages.
struct PagesTail: View {
    @ObservedObject var pages: Pages

    var body: some View {
        switch pages.tail {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 44)
        case .trouble:
            Button("Try again") { pages.next() }.buttonStyle(SoftButtonStyle()).padding(.top, 6)
        case .more, .end, .gone:
            EmptyView()
        }
    }
}
