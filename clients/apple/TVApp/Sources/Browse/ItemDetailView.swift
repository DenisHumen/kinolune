// SPDX-License-Identifier: MPL-2.0
// TV-007: Detail of a movie, show or episode: backdrop hero with a
// darkening gradient, title, facts, overview and actions; a show gets
// season tabs and the episodes of the selected season.
// TV-009: Play/Resume opens the player (PlayerView) over the app. BUG-133: a
// show plays the episode it goes on with, the button names it.
// DSN-030 (v2): the light of the screen is the colour of the poster
// (ArtworkTint), the poster beside the title, facts as glass chips, Play as
// the main pill, season tabs as chips (the player's style).
// TV-019 (owner 2026-12-08): a short overview with «More», the ratings and
// the age rating on the one line of facts (DetailFacts.swift); a show has a
// compact hero, so the season tabs and the first episodes are on the first
// screen.
import SwiftUI

/// An item the player is open for (`fullScreenCover(item:)`).
struct PlayRequest: Identifiable, Equatable {
    var itemID: String
    var id: String { itemID }
}

struct ItemDetailView: View {
    let id: String
    var initialSeason: Int?

    @EnvironmentObject private var browse: BrowseModel
    @EnvironmentObject private var router: AppRouter
    /// SYNC-023: where another device is in this title right now.
    @ObservedObject private var live = LivePlayback.shared

    @State private var item: TVItem?
    @State private var loaded = false
    @State private var genres: [String] = []
    @State private var details = ItemFacts()
    @State private var seasons: [SeasonGroup] = []
    @State private var selectedSeason: Int?
    @State private var playing: PlayRequest?
    @State private var noPlayer = false
    @FocusState private var focusedSeason: Int?
    @FocusState private var playFocused: Bool
    /// The page has opened on Play once; later returns keep their focus.
    @State private var openedOnPlay = false
    /// BUG-099: the episode opened from this page; back from it, the same
    /// season stays selected and the focus returns to that card.
    @State private var openedEpisode: String?
    @State private var refocusEpisode: String?
    @StateObject private var dwell = FocusDwell()

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                if let item {
                    summary(item)
                    if item.kind == .show { seasonSection }
                } else if loaded {
                    EmptyLibraryNote(
                        title: String(localized: "This item is no longer in the library"),
                        detail: String(localized: "Its file may have been removed or renamed."),
                        id: "detail-missing"
                    ) { router.pop() }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(.top, compact ? 12 : Theme.safeVertical)
            .padding(.bottom, compact ? 0 : Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollClipDisabled()
        .defaultFocus($playFocused, true, priority: .userInitiated)
        .background(LampBackground(item: lit, art: lit.flatMap(browse.light), page: .show))
        .task(id: id) { await load() }
        .fullScreenCover(item: $playing, onDismiss: {
            // The player saved the position: new Resume, Continue Watching.
            Task {
                let played = next?.id
                let season = selectedSeason
                await load()
                // BUG-133: the page follows to the season of the next episode
                // only when that episode changed.
                if next?.id != played, let number = next?.season {
                    selectedSeason = number
                } else if let season, seasons.contains(where: { $0.number == season }) {
                    selectedSeason = season
                }
                await browse.load()
            }
        }) { request in
            if let library = browse.playback {
                PlayerView(itemID: request.itemID, library: library)
            }
        }
        .alert("This library can't play here", isPresented: $noPlayer) {
            Button("OK", role: .cancel) {}
        }
    }

    /// What lights the page: the card it was opened from while it loads.
    private var lit: TVItem? { item ?? (loaded ? nil : browse.known(id)) }

    /// A show: everything above its episodes is compact.
    private var compact: Bool { item?.kind == .show }

    private func play(_ item: TVItem) {
        guard browse.playback != nil else {
            noPlayer = true
            return
        }
        if item.kind == .show {
            guard let episode = next else { return }
            playing = PlayRequest(itemID: episode.id)
        } else {
            playing = PlayRequest(itemID: item.id)
        }
    }

    private func load() async {
        // An episode opened while this load runs waits for the next one.
        let returning = openedEpisode
        // Read first, shown together: the page does not grow line by line.
        let found = await browse.item(id: id)
        guard let found else {
            item = nil
            loaded = true
            return
        }
        let itemGenres = await browse.genres(id: found.kind == .episode ? (found.showID ?? id) : id)
        let itemDetails = await browse.facts(id: id)
        let itemSeasons = found.kind == .show ? await browse.seasons(showID: id) : []
        genres = itemGenres
        details = itemDetails
        seasons = itemSeasons
        item = found
        loaded = true
        if found.kind == .show {
            // `.task` runs again on every return to this page (BUG-099):
            // the season the user picked wins over the initial one.
            let kept = selectedSeason.flatMap { n in seasons.first { $0.number == n }?.number }
            selectedSeason = kept
                ?? initialSeason.flatMap { n in seasons.first { $0.number == n }?.number }
                ?? next.flatMap { e in seasons.first { $0.episodes.contains { $0.id == e.id } }?.number }
                ?? seasons.first?.number
            refocusEpisode = nil
            if let returning,
               let season = seasons.first(where: { $0.episodes.contains { $0.id == returning } }) {
                selectedSeason = season.number
                refocusEpisode = returning
            }
            // Once: a later load keeps the season picked since (BUG-261).
            if openedEpisode == returning { openedEpisode = nil }
        }
    }

    // MARK: Summary

    private func summary(_ item: TVItem) -> some View {
        HStack(alignment: .bottom, spacing: 56) {
            if item.kind != .episode {
                ArtworkImage(url: item.posterURL, placeholderIcon: item.placeholderIcon,
                             title: item.title)
                    .frame(width: compact ? 270 : 320, height: compact ? 405 : 480)
                    .clipShape(RoundedRectangle(cornerRadius: V2.artRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: V2.artRadius, style: .continuous)
                            .strokeBorder(V2.palette.edge, lineWidth: 1)
                    }
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: compact ? 16 : 22) {
                if let label = item.episodeLabel {
                    Text([item.showTitle, label].compactMap { $0 }.joined(separator: " · "))
                        .font(.headline)
                        .foregroundStyle(V2.palette.accent2)
                }
                title(item)
                if let original = item.originalTitle, original != item.title {
                    Text(original)
                        .font(compact ? .callout : .title3)
                        .foregroundStyle(V2.palette.textMuted)
                        .lineLimit(1)
                }
                DetailFactsRow(facts: facts(item), details: details, genres: genres)
                if let overview = item.overview, !overview.isEmpty {
                    DetailOverview(title: item.title, text: overview)
                }
                actions(item)
            }
        }
        .padding(.top, item.kind == .episode ? 260 : (compact ? 0 : 120))
    }

    /// Two large lines; on a show one line, or two smaller ones when the
    /// title is long, so the episodes below stay on the screen.
    @ViewBuilder
    private func title(_ item: TVItem) -> some View {
        if compact {
            ViewThatFits(in: .horizontal) {
                titleText(item, size: 60).lineLimit(1).fixedSize()
                titleText(item, size: 38).lineLimit(2)
            }
        } else {
            titleText(item, size: 72).lineLimit(2).minimumScaleFactor(0.7)
        }
    }

    private func titleText(_ item: TVItem, size: CGFloat) -> some View {
        Text(item.title)
            .font(.system(size: size, weight: .bold))
            .foregroundStyle(V2.palette.text)
            .accessibilityIdentifier("detail-title")
    }

    private func facts(_ item: TVItem) -> [String] {
        var parts: [String] = []
        switch item.kind {
        case .movie: parts.append(String(localized: "Movie"))
        case .show: parts.append(String(localized: "Show"))
        case .episode, .track: break
        }
        if let year = item.year { parts.append(String(year)) }
        if let minutes = item.minutes { parts.append(String(localized: "\(minutes) min")) }
        if item.kind == .show, !seasons.isEmpty {
            let regular = seasons.filter { $0.number != 0 }.count
            parts.append(String(localized: "\(regular) seasons"))
        }
        if item.watched { parts.append(String(localized: "Watched")) }
        return parts
    }

    private func actions(_ item: TVItem) -> some View {
        HStack(spacing: 30) {
            Button {
                play(item)
            } label: {
                HStack(spacing: 14) {
                    PaIcon.play.image()
                        .resizable()
                        .frame(width: 30, height: 30)
                    Text(LocalizedStringKey(playTitle(item)))
                }
            }
            .buttonStyle(PillButtonStyle(kind: .primary))
            .accessibilityIdentifier("detail-play")
            .focused($playFocused)
            .onAppear(perform: openOnPlay)
            if item.kind == .episode, let showID = item.showID {
                Button("Go to Show") {
                    router.open(.season(showID: showID, number: item.season ?? 1))
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("detail-go-to-show")
            }
            if let progress = live.progress(of: item.id, stored: item.progress), progress > 0 {
                HStack(spacing: 14) {
                    ProgressBar(progress: progress)
                        .frame(width: 180)
                        .clipShape(Capsule())
                    Text("\(Int(progress * 100))% watched")
                        .monospacedDigit()
                        .accessibilityIdentifier("detail-progress")
                        .font(.callout)
                        .foregroundStyle(V2.palette.textMuted)
                }
            }
        }
        .padding(.top, compact ? 6 : 14)
    }

    /// «More» above Play and the season tabs take the focus too, and the
    /// system may give it to them while the page is being laid out: the page
    /// opens on Play.
    private func openOnPlay() {
        guard !openedOnPlay else { return }
        openedOnPlay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { playFocused = true }
    }

    private func playTitle(_ item: TVItem) -> String {
        if item.kind == .show {
            guard let next, let code = next.episodeLabel else { return String(localized: "Play") }
            return (next.progress ?? 0) > 0
                ? String(localized: "Resume \(code)") : String(localized: "Play \(code)")
        }
        if let progress = item.progress, progress > 0, !item.watched { return String(localized: "Resume") }
        return String(localized: "Play")
    }

    // MARK: Seasons

    /// BUG-133: what Play plays, and where the row of episodes opens.
    private var next: TVItem? { SeasonGroup.next(in: seasons) }

    private var current: SeasonGroup? { seasons.first { $0.number == selectedSeason } }

    @ViewBuilder
    private var seasonSection: some View {
        if seasons.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 24) {
                        ForEach(seasons) { season in
                            Button {
                                selectedSeason = season.number
                            } label: {
                                Text(season.title)
                            }
                            .buttonStyle(TabChipStyle(selected: season.number == selectedSeason))
                            .focused($focusedSeason, equals: season.number)
                            .accessibilityIdentifier("season-tab-\(season.number)")
                            .accessibilityAddTraits(season.number == selectedSeason ? .isSelected : [])
                        }
                        // Beside the tabs, not as a line of its own: the
                        // episodes come right under the tabs.
                        if let current {
                            Text(verbatim: current.title + " · " + String(localized: "\(current.episodes.count) episodes"))
                                .font(.system(size: 26, weight: .medium))
                                .foregroundStyle(V2.palette.textMuted)
                                .accessibilityIdentifier("season-episodes")
                                .padding(.leading, 12)
                        }
                    }
                    .padding(.vertical, 12)
                }
                .scrollClipDisabled()
                .focusSection()
                // Coming down from Play lands on the selected season, not
                // on the tab that happens to be under the button.
                .defaultFocus($focusedSeason, selectedSeason, priority: .userInitiated)
                // Moving through the tabs switches the season, like the
                // tvOS tab bar.
                .onChange(of: focusedSeason) { _, number in
                    guard let number, number != selectedSeason else { return }
                    // The cards of a season are made anew each time it is
                    // shown: the episode opened before must not take the
                    // focus from the tabs again (BUG-261).
                    refocusEpisode = nil
                    selectedSeason = number
                }

                if let current {
                    CardRow(
                        items: current.episodes,
                        start: current.episodes.contains { $0.id == next?.id } ? next?.id : nil
                    ) { episode in
                        WideCard(
                            item: episode, inShow: true,
                            focus: .from(dwell, row: "episodes", around: dwell.lit ? CardLight.neighbour : 0),
                            refocus: refocusEpisode == episode.id
                        ) {
                            openedEpisode = episode.id
                            router.open(.item(id: episode.id))
                        }
                    }
                    .focusSection()
                }
            }
        }
    }
}
