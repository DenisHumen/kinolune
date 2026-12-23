// SPDX-License-Identifier: MPL-2.0
// EXT-005: the episodes of one season; a tap turns the episode on.
import SwiftUI
import WatchRemoteKit

struct EpisodesScreen: View {
    @ObservedObject var model: TitleModel
    @EnvironmentObject private var library: WatchLibrary
    @EnvironmentObject private var router: Router
    @StateObject private var pages = Pages()
    @State private var shown: Int?
    @State private var scrolled = false

    var body: some View {
        Group {
            if pages.items.isEmpty, case let .trouble(trouble) = pages.tail {
                StateMessage(trouble) { pages.next() }
            } else {
                ScrollViewReader { scroll in list(scroll) }
            }
        }
        .navigationTitle(several ? Text("Episodes") : Text(verbatim: CardText.season(season)))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { read() }
        .onChange(of: model.season) { read() }
        .onChange(of: library.staleArt) { old, new in
            if pages.show(new.subtracting(old)) { read() }
        }
        .onChange(of: pages.tail) { _, tail in
            if tail == .gone { router.gone(.title(model.card)) }
        }
    }

    private var several: Bool { (model.page?.seasons.count ?? 0) > 1 }
    private var season: Int { model.season ?? 1 }

    private func list(_ scroll: ScrollViewProxy) -> some View {
        List {
            if several {
                NavigationLink(value: Route.seasons(model)) {
                    HStack {
                        Text(verbatim: CardText.season(season))
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.footnote)
                            .foregroundStyle(WatchPalette.current.muted)
                            .accessibilityHidden(true)
                    }
                }
            }
            ForEach(pages.items) { card in
                Button { router.play(card, from: model) } label: { EpisodeRow(card: card) }
                    .disabled(model.waiting)
                    .id(card.id)
                    .onAppear { pages.shown(card) }
            }
            if pages.isEmpty {
                Text("Nothing here yet")
                    .foregroundStyle(WatchPalette.current.muted)
                    .listRowBackground(Color.clear)
            }
            if pages.hasTail { PagesTail(pages: pages).listRowBackground(Color.clear) }
        }
        .onChange(of: pages.items.isEmpty) { _, empty in
            // Once: to the episode the person is at.
            guard !empty, !scrolled else { return }
            scrolled = true
            if let id = model.page?.play?.id, pages.items.first?.id != id { scroll.scrollTo(id, anchor: .center) }
        }
    }

    private func read() {
        // Back from the film the marks are read again; a list that was
        // scrolled further stays where it is.
        let again = shown == season
        if again, pages.tail == .loading || pages.items.count > 30 { return }
        shown = season
        let show = model.page?.card.id ?? model.card.id
        pages.start(keep: again) { [library, season] offset in
            await library.episodes(show, season: season, offset: offset)
        }
    }
}

private struct EpisodeRow: View {
    let card: WatchCard

    var body: some View {
        HStack(spacing: 10) {
            Thumb(card: card, shape: .wide)
            VStack(alignment: .leading, spacing: 1) {
                Text(card.episodeName).lineLimit(2)
                if !card.episodeLine.isEmpty {
                    Text(card.episodeLine)
                        .font(.footnote)
                        .foregroundStyle(WatchPalette.current.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Watch"))
    }
}

/// Only for a show with several seasons.
struct SeasonsScreen: View {
    @ObservedObject var model: TitleModel
    @EnvironmentObject private var router: Router

    var body: some View {
        List(model.page?.seasons ?? []) { season in
            Button {
                model.season = season.number
                router.back()
            } label: {
                HStack {
                    Text(verbatim: CardText.season(season.number))
                    Spacer(minLength: 4)
                    if model.season == season.number {
                        Image(systemName: "checkmark").foregroundStyle(WatchPalette.current.accent)
                    }
                }
            }
            .accessibilityAddTraits(model.season == season.number ? .isSelected : [])
        }
        .navigationTitle("Seasons")
        .navigationBarTitleDisplayMode(.inline)
    }
}
