// SPDX-License-Identifier: MPL-2.0
// EXT-005: search by voice, by hand or by keys: the input of watchOS.
import SwiftUI
import WatchRemoteKit

/// A button that asks for words and gives them back.
struct SearchLink<Label: View>: View {
    @ViewBuilder let label: () -> Label
    let found: (String) -> Void

    var body: some View {
        TextFieldLink(prompt: Text("Search"), label: label) { text in
            if let words = WatchWire.query(text) { found(words) }
        }
    }
}

struct SearchScreen: View {
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var router: Router
    @StateObject private var pages = Pages()
    @State private var text: String
    @State private var searched: String?
    private let first: String

    init(text: String) {
        first = text
        _text = State(initialValue: text)
    }

    var body: some View {
        List {
            SearchLink {
                Label {
                    Text(verbatim: text).lineLimit(1)
                } icon: {
                    Image(systemName: "mic").foregroundStyle(WatchPalette.current.muted)
                }
            } found: { words in
                text = words
                search()
            }
            .accessibilityLabel(Text("Search"))
            .accessibilityValue(Text(verbatim: text))
            ForEach(pages.items) { card in
                NavigationLink(value: Route.title(card)) { row(card) }
            }
            if pages.isEmpty {
                Text("Nothing found")
                    .foregroundStyle(WatchPalette.current.muted)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
            }
            if pages.hasTail { PagesTail(pages: pages).listRowBackground(Color.clear) }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(.inline)
        // Not again when a found title is closed.
        .onAppear { if searched != text { search() } }
        .onChange(of: router.rereads) { search() }
        .onChange(of: library.staleArt) { old, new in
            if pages.show(new.subtracting(old)) { search() }
        }
        .onChange(of: pages.tail) { _, tail in
            // The search was locked on the iPhone.
            if tail == .gone { router.gone(.search(first)) }
        }
    }

    private func search() {
        let again = searched == text
        searched = text
        pages.start(single: true, keep: again) { [library, text] _ in await library.search(text) }
    }

    private func row(_ card: WatchCard) -> some View {
        HStack(spacing: 10) {
            Thumb(card: card, shape: .poster)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.title).lineLimit(2)
                Text(card.kindLine).font(.footnote).foregroundStyle(WatchPalette.current.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}
