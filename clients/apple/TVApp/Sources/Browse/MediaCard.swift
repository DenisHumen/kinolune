// SPDX-License-Identifier: MPL-2.0
// TV-007: cards of the TV screens on the system focus engine: posters 2:3,
// Continue Watching cards 16:9 with a progress bar.
// DSN-030 (v2): placeholder art in the palette instead of an icon, captions
// that light up with the focus, cards report their focus.
// DSN-055: the look with and without the focus is LampCardStyle (Lamp.swift).
// TV-020: watched cards are dimmed until focused (ViewSettings.swift).
import SwiftUI

/// Poster or backdrop of an item, with a neutral placeholder while it
/// loads or when there is no image.
struct ArtworkImage: View {
    let url: URL?
    let placeholderIcon: PaIcon
    /// Title set on the placeholder art (cards); nil shows the icon.
    var title: String?
    /// The side of a small card in pixels (``CachedImage``).
    var pixels: Int?

    var body: some View {
        // The placeholder takes the size it is given; the image only fills
        // it (as an overlay a filled image cannot grow the frame).
        PlaceholderArt(title: title, icon: placeholderIcon)
            .overlay {
                if let url { CachedImage(url: url, pixels: pixels) }
            }
            .clipped()
    }
}

extension TVItem {
    var placeholderIcon: PaIcon {
        switch kind {
        case .movie: .movie
        case .show, .episode: .tvShow
        case .track: .music
        }
    }
}

extension TVItem {
    /// What VoiceOver says for a card: the title, and that it is watched.
    var spokenTitle: String {
        watched ? cardTitle + ", " + String(localized: "Watched") : cardTitle
    }
}

/// Keeps the top of a page and the tab bar on screen while the focus is on
/// the first line, so Up goes to the tabs (BUG-120, BUG-240). The focus
/// engine asks for the place it scrolls to; a scroll of our own beside its
/// own is lost while it still moves (BUG-298).
struct TopOfPageBehavior: ScrollTargetBehavior {
    /// Measured in the simulator (DSN-055): to show a card of the first line
    /// the engine goes at most 84 points down; to the second line of Home 536
    /// and more, to the second row of a grid 240.
    var reach: CGFloat = 300

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        if context.axes.contains(.vertical), target.rect.minY < reach { target.rect.origin.y = 0 }
    }
}

/// A 2:3 poster card with its words under it.
struct PosterCard: View {
    static let width: CGFloat = 260

    enum Words {
        /// Always there, two lines.
        case always
        /// A wall of posters: only under the one in focus, in its width.
        case wall
        /// A shelf of Home: only under the one in focus, in one large line.
        case shelf
    }

    let item: TVItem
    var words = Words.always
    var focus = CardFocus()
    let action: () -> Void
    @FocusState private var focused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast

    /// Words that come with the focus are always there for who needs them.
    private var spelled: Bool { words == .always || voiceOver || contrast == .increased }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                // BUG-909: a frame of the film says more than an empty card.
                ArtworkImage(url: item.posterURL ?? item.backdropURL, placeholderIcon: item.placeholderIcon,
                             title: item.cardTitle)
                    .frame(width: Self.width, height: Self.width * 1.5)
                    .overlay(alignment: .bottom) { LiveProgressBar(item: item) }
                    .watchedArtwork(item.watched, focused: focused, around: focus.around)
            }
            .buttonStyle(LampCardStyle.poster)
            .mediaMenu(item)
            .focused($focused)
            .accessibilityIdentifier("card-" + item.id)
            .accessibilityLabel(item.spokenTitle)
            if spelled {
                CardCaption(title: item.cardTitle, subtitle: item.cardSubtitle, focused: focused)
                    .padding(.top, 22)
            } else if words == .shelf {
                LampName(title: item.cardTitle, place: CGSize(width: Self.width, height: 46), shown: focused)
                    .padding(.top, 34)
            } else {
                WallCaption(title: item.cardTitle, subtitle: item.cardSubtitle)
                    .padding(.top, 28)
                    .opacity(focused ? 1 : 0)
                    .animation(.easeOut(duration: 0.16), value: focused)
            }
        }
        .frame(width: Self.width)
        .onChange(of: focused) { _, now in focus.changed(item, now) }
    }
}

/// Two lines in the width of a poster: a long name takes both, a short one
/// leaves the second for the year.
private struct WallCaption: View {
    let title: String
    let subtitle: String?

    var body: some View {
        ViewThatFits(in: .vertical) {
            VStack(alignment: .leading, spacing: 0) {
                name.fixedSize(horizontal: false, vertical: true)
                if let subtitle { Text(subtitle).foregroundStyle(V2.palette.accent2).lineLimit(1) }
            }
            name.lineLimit(2)
        }
        .font(.system(size: 25, weight: .medium))
        .frame(width: PosterCard.width, height: 64, alignment: .topLeading)
        .accessibilityHidden(true)
    }

    private var name: some View { Text(title).foregroundStyle(V2.palette.text) }
}

/// A 16:9 card of an episode: its still, else a backdrop.
struct WideCard: View {
    static let width: CGFloat = 410

    let item: TVItem
    /// Inside a show's Detail the show is known: the caption is the
    /// episode's own title.
    var inShow = false
    var focus = CardFocus()
    /// Turning true takes the focus (BUG-099: back from this episode).
    var refocus = false
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            wide
            CardCaption(
                title: inShow ? item.title : item.cardTitle,
                subtitle: inShow ? item.episodeLabel : item.cardSubtitle,
                focused: focused, size: 29
            )
        }
        .frame(width: Self.width)
        .onChange(of: focused) { _, now in focus.changed(item, now) }
        .onChange(of: refocus, initial: true) { _, now in
            guard now else { return }
            // After the page is back on screen and laid out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { focused = true }
        }
    }

    private var wide: some View {
        Button(action: action) {
            ArtworkImage(url: item.backdropURL ?? item.posterURL, placeholderIcon: item.placeholderIcon,
                         title: inShow ? item.episodeLabel : item.cardTitle)
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay(alignment: .bottom) { LiveProgressBar(item: item) }
                .watchedArtwork(item.watched, focused: focused, around: focus.around)
        }
        .buttonStyle(LampCardStyle())
        .mediaMenu(item, inShow ? .episode : .card)
        .focused($focused)
        .accessibilityIdentifier("card-" + item.id)
        .accessibilityLabel(item.spokenTitle)
    }
}

struct CardCaption: View {
    let title: String
    let subtitle: String?
    var focused = false
    var size: CGFloat = 25
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(focused ? V2.palette.text : V2.palette.accent2)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 25))
                    .foregroundStyle(V2.palette.accent2)
                    .lineLimit(1)
            }
        }
        // The focused card grows: its caption follows it down a little.
        .offset(y: focused && !reduceMotion ? 12 : 0)
        .animation(.easeOut(duration: 0.2), value: focused)
        .accessibilityHidden(true)
    }
}

/// Thin watched-part bar at the bottom of a card (`poster.progress-*`).
struct ProgressBar: View {
    let progress: Double?

    var body: some View {
        if let progress, progress > 0 {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(V2.palette.progressTrack)
                    Rectangle()
                        .fill(V2.palette.text)
                        .frame(width: geo.size.width * min(1, progress))
                }
            }
            .frame(height: 8)
        }
    }
}

/// The bar of a title: it moves while another device plays it (SYNC-023).
struct LiveProgressBar: View {
    let item: TVItem
    @ObservedObject private var live = LivePlayback.shared

    var body: some View {
        ProgressBar(progress: live.progress(of: item.id, stored: item.progress))
    }
}

/// A horizontal row of cards, titled unless what is above names it.
struct CardRow<Card: View>: View {
    var title: String?
    var id = ""
    /// The focus is in this row: its title is as bright as the text.
    var lit = false
    /// The room under the cards: none where they bring their own.
    var under: CGFloat = 26
    let items: [TVItem]
    /// The item the row opens on (BUG-133: the next episode).
    var start: String?
    let card: (TVItem) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                Text(title)
                    .font(.system(size: 31, weight: .semibold))
                    .foregroundStyle(lit ? V2.palette.text : V2.palette.accent2)
                    .animation(.easeOut(duration: 0.2), value: lit)
                    .accessibilityIdentifier(id)
            }
            ScrollViewReader { row in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                        ForEach(items) { card($0).id($0.id) }
                    }
                    // Room for the picture in focus and its rim.
                    .padding(.top, 36)
                    .padding(.bottom, under)
                }
                .scrollClipDisabled()
                .onChange(of: start, initial: true) { _, id in
                    if let id { row.scrollTo(id, anchor: .center) }
                }
            }
        }
    }
}
