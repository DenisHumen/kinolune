// SPDX-License-Identifier: MPL-2.0
// TV-007: cards of the TV screens on the system focus engine. `.card`
// button style gives the focus lift, shadow and the parallax tilt of the
// Siri Remote touch surface; posters 2:3, Continue Watching cards 16:9 with
// a progress bar.
import SwiftUI

/// Poster or backdrop of an item, with a neutral placeholder while it
/// loads or when there is no image.
struct ArtworkImage: View {
    let url: URL?
    let placeholderIcon: PaIcon

    var body: some View {
        // The colour takes the size it is given; the image only fills it
        // (as an overlay a filled image cannot grow the frame).
        Theme.Color.bgElevated2
            .overlay {
                placeholderIcon.image()
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
                    .foregroundStyle(Theme.Color.textTertiary)
            }
            .overlay {
                if let url {
                    AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        }
                    }
                }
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

/// A 2:3 poster card with the title under it.
struct PosterCard: View {
    static let width: CGFloat = 240

    let item: TVItem
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: action) {
                ArtworkImage(url: item.posterURL, placeholderIcon: item.placeholderIcon)
                    .frame(width: Self.width, height: Self.width * 1.5)
                    .overlay(alignment: .bottom) { ProgressBar(progress: item.progress) }
            }
            .buttonStyle(.card)
            .accessibilityIdentifier("card-" + item.id)
            .accessibilityLabel(item.cardTitle)
            CardCaption(title: item.cardTitle, subtitle: item.cardSubtitle)
        }
        .frame(width: Self.width)
    }
}

/// A 16:9 card for Continue Watching (episode still or backdrop).
struct WideCard: View {
    static let width: CGFloat = 420

    let item: TVItem
    /// Inside a show's Detail the show is known: the caption is the
    /// episode's own title.
    var inShow = false
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            wide
            CardCaption(
                title: inShow ? item.title : item.cardTitle,
                subtitle: inShow ? item.episodeLabel : item.cardSubtitle
            )
        }
        .frame(width: Self.width)
    }

    private var wide: some View {
        Button(action: action) {
            ArtworkImage(url: item.backdropURL ?? item.posterURL, placeholderIcon: item.placeholderIcon)
                .frame(width: Self.width, height: Self.width * 9 / 16)
                .overlay(alignment: .bottom) { ProgressBar(progress: item.progress) }
                .overlay(alignment: .topLeading) {
                    if item.upNext {
                        Text("Up Next")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(14)
                    }
                }
        }
        .buttonStyle(.card)
        .accessibilityIdentifier("card-" + item.id)
        .accessibilityLabel(item.cardTitle)
    }
}

struct CardCaption: View {
    let title: String
    let subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(Theme.Color.textPrimary)
                .lineLimit(1)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(Theme.Color.textSecondary)
                    .lineLimit(1)
            }
        }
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
                    Rectangle().fill(.black.opacity(0.45))
                    Rectangle()
                        .fill(PaTokens.posterProgressFill)
                        .frame(width: geo.size.width * min(1, progress))
                }
            }
            .frame(height: 8)
        }
    }
}

/// A titled horizontal row of cards.
struct CardRow<Card: View>: View {
    let title: String
    let id: String
    let items: [TVItem]
    let card: (TVItem) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.Color.textSecondary)
                .accessibilityIdentifier(id)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                    ForEach(items) { card($0) }
                }
                // Room for the focus lift and shadow of the card style.
                .padding(.vertical, 30)
                .padding(.horizontal, Theme.safeHorizontal)
            }
            .scrollClipDisabled()
            .padding(.horizontal, -Theme.safeHorizontal)
        }
    }
}
