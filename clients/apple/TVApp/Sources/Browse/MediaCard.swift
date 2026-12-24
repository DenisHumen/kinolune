// SPDX-License-Identifier: MPL-2.0
// TV-007: cards of the TV screens on the system focus engine. `.card`
// button style gives the focus lift, shadow and the parallax tilt of the
// Siri Remote touch surface; posters 2:3, Continue Watching cards 16:9 with
// a progress bar.
// DSN-030 (v2): placeholder art in the palette instead of an icon, captions
// that light up with the focus, cards report their focus (the selection
// plaque) and lose some colour while a neighbour keeps the focus (FocusDwell).
// TV-020: watched cards are dimmed until focused (ViewSettings.swift).
import SwiftUI

/// Poster or backdrop of an item, with a neutral placeholder while it
/// loads or when there is no image.
struct ArtworkImage: View {
    let url: URL?
    let placeholderIcon: PaIcon
    /// Title set on the placeholder art (cards); nil shows the icon.
    var title: String?
    var tint: Color = V2.palette.accent

    var body: some View {
        // The placeholder takes the size it is given; the image only fills
        // it (as an overlay a filled image cannot grow the frame).
        PlaceholderArt(title: title, tint: tint, icon: placeholderIcon)
            .overlay {
                if let url { CachedImage(url: url) }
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

/// What a row or a grid tells its cards: focus reports and the dim state.
struct CardFocus {
    var changed: @MainActor (TVItem, Bool) -> Void = { _, _ in }
    var dimmed: @MainActor (String) -> Bool = { _ in false }

    @MainActor
    static func from(_ dwell: FocusDwell) -> CardFocus {
        CardFocus(changed: { dwell.changed($0, focused: $1) }, dimmed: { dwell.isDimmed($0) })
    }

    /// The same, for the first line of a page: a card with the focus keeps
    /// the top of the page on screen.
    @MainActor
    func keeping(_ top: TopOfPage, scroll: @escaping @MainActor () -> Void) -> CardFocus {
        CardFocus(changed: { item, focused in
            changed(item, focused)
            top.changed(item.id, focused: focused, scroll: scroll)
        }, dimmed: dimmed)
    }
}

/// Shows the top of a page after the focus engine has scrolled to a card of
/// its first line. The engine does not tell when it is done, and on a busy
/// device it ends after our scroll and cuts the tab bar (BUG-298): so once
/// more a little later, if the card still has the focus.
@MainActor
final class TopOfPage {
    private var card: String?

    func changed(_ id: String, focused: Bool, scroll: @escaping @MainActor () -> Void) {
        guard focused else {
            if card == id { card = nil }
            return
        }
        card = id
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            scroll()
            try? await Task.sleep(for: .milliseconds(500))
            if self?.card == id { scroll() }
        }
    }
}

extension ScrollViewProxy {
    @MainActor
    func toTop(_ id: String) {
        withAnimation(.easeOut(duration: 0.25)) { scrollTo(id, anchor: .top) }
    }
}

/// A 2:3 poster card with the title under it.
struct PosterCard: View {
    static let width: CGFloat = 240

    let item: TVItem
    var focus = CardFocus()
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: action) {
                ArtworkImage(url: item.posterURL, placeholderIcon: item.placeholderIcon,
                             title: item.cardTitle, tint: item.paletteTint)
                    .frame(width: Self.width, height: Self.width * 1.5)
                    .watchedArtwork(item.watched, focused: focused)
                    .overlay(alignment: .bottom) { LiveProgressBar(item: item) }
            }
            .buttonStyle(.card)
            .focused($focused)
            .accessibilityIdentifier("card-" + item.id)
            .accessibilityLabel(item.spokenTitle)
            CardCaption(title: item.cardTitle, subtitle: item.cardSubtitle, focused: focused)
        }
        .frame(width: Self.width)
        .dimmed(focus.dimmed(item.id))
        .onChange(of: focused) { _, now in focus.changed(item, now) }
    }
}

/// A 16:9 card for Continue Watching (episode still or backdrop).
struct WideCard: View {
    static let width: CGFloat = 420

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
                focused: focused
            )
        }
        .frame(width: Self.width)
        .dimmed(focus.dimmed(item.id))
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
                         title: inShow ? item.episodeLabel : item.cardTitle, tint: item.paletteTint)
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .watchedArtwork(item.watched, focused: focused)
                .overlay(alignment: .bottom) { LiveProgressBar(item: item) }
                .overlay(alignment: .topLeading) {
                    if item.upNext {
                        Text("Up Next")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(V2.palette.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .glass(.thin, cornerRadius: 999)
                            .padding(14)
                    }
                }
        }
        .buttonStyle(.card)
        .focused($focused)
        .accessibilityIdentifier("card-" + item.id)
        .accessibilityLabel(item.spokenTitle)
    }
}

struct CardCaption: View {
    let title: String
    let subtitle: String?
    var focused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(focused ? V2.palette.text : V2.palette.text.opacity(0.78))
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(focused ? V2.palette.accent2 : V2.palette.textMuted)
                    .lineLimit(1)
            }
        }
        // The focused card grows: its caption follows it down a little.
        .offset(y: focused ? 12 : 0)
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
                        .fill(V2.palette.accent)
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
    let items: [TVItem]
    /// The item the row opens on (BUG-133: the next episode).
    var start: String?
    let card: (TVItem) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(V2.palette.text.opacity(0.9))
                    .accessibilityIdentifier(id)
            }
            ScrollViewReader { row in
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                        ForEach(items) { card($0).id($0.id) }
                    }
                    // Room for the focus lift and shadow of the card style.
                    .padding(.vertical, 30)
                    .padding(.horizontal, Theme.safeHorizontal)
                }
                .scrollClipDisabled()
                .padding(.horizontal, -Theme.safeHorizontal)
                .onChange(of: start, initial: true) { _, id in
                    if let id { row.scrollTo(id, anchor: .center) }
                }
            }
        }
    }
}
