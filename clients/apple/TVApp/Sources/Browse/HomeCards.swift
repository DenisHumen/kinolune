// SPDX-License-Identifier: MPL-2.0
// DSN-055: the first row of Home and the words under the card in focus
// (docs/design/tvos-glass-light.md, section 4.1): one name on the screen, and
// it always belongs to the film the light is on.
import SwiftUI
import UIKit

/// The name of a card, wider than the card itself, and one fact.
struct LampName: View {
    static let mostWidth: CGFloat = 900
    static let small: CGFloat = 38
    /// The right edge of the page: a name that would pass it moves back.
    static let pageEnd: CGFloat = 1840

    let title: String
    var fact: String?
    /// The size of a name that fits into ``mostWidth``.
    var size: CGFloat = LampName.small
    /// The place kept under the card, whether the name shows or not.
    let place: CGSize
    let shown: Bool

    var body: some View {
        let fit = Self.fit(title, size: size)
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: fit.size, weight: .semibold))
                .foregroundStyle(V2.palette.text)
                .lineLimit(1)
                .frame(width: fit.width, alignment: .leading)
            if let fact {
                Text(fact)
                    .font(.system(size: 29))
                    .foregroundStyle(V2.palette.accent2)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .fixedSize()
        .visualEffect { [end = Self.pageEnd] content, place in
            content.offset(x: min(0, end - place.frame(in: .global).maxX))
        }
        .frame(width: place.width, height: place.height, alignment: .topLeading)
        .opacity(shown ? 1 : 0)
        // The old name is gone before the new one comes: nothing flies.
        .animation(shown ? .easeOut(duration: 0.16).delay(0.08) : .easeOut(duration: 0.08), value: shown)
        .accessibilityHidden(true)
    }

    /// The size and the width of a name: `size` while it fits, else small.
    static func fit(_ title: String, size: CGFloat) -> (size: CGFloat, width: CGFloat) {
        func width(_ size: CGFloat) -> CGFloat {
            let font = UIFont.systemFont(ofSize: size, weight: .semibold)
            return (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + 2
        }
        let wide = width(size)
        if wide <= mostWidth { return (size, wide) }
        return (min(size, small), min(mostWidth, width(min(size, small))))
    }
}

extension TVItem {
    /// What is left of an item in progress, in minutes.
    static func minutesLeft(progress: Double?, durationMs: Int64?) -> Int? {
        guard let progress, progress > 0, progress < 1, let durationMs, durationMs > 0 else { return nil }
        return max(1, Int((Double(durationMs) * (1 - progress) / 60000).rounded()))
    }

    /// «52 min left»; without a length, the share watched.
    static func left(progress: Double?, durationMs: Int64?) -> String? {
        guard let progress, progress > 0 else { return nil }
        if let minutes = minutesLeft(progress: progress, durationMs: durationMs) {
            return String(localized: "\(minutes) min left")
        }
        return String(localized: "\(Int(progress * 100))% watched")
    }

    /// The one fact under the name on Home.
    var homeFact: String? {
        if let left = Self.left(progress: progress, durationMs: durationMs), !watched {
            return [episodeLabel, left].compactMap { $0 }.joined(separator: " · ")
        }
        let length = minutes.map { String(localized: "\($0) min") }
        let parts = kind == .episode
            ? [upNext ? String(localized: "Up Next") : nil, episodeLabel, length]
            : [year.map(String.init), length]
        let text = parts.compactMap { $0 }.joined(separator: " · ")
        return text.isEmpty ? nil : text
    }
}

/// A card of the first row: the first one is wide by its place, not by the
/// focus, so nothing changes its size under the remote.
struct LeadCard: View {
    static let height: CGFloat = 306
    static let wide: CGFloat = 540
    static let narrow: CGFloat = 204
    static let nameHeight: CGFloat = 106

    let item: TVItem
    /// The show of an episode: its pictures are larger than a still.
    let show: TVItem?
    let isWide: Bool
    let named: Bool
    var focus = CardFocus()
    /// The focus scope of the page: its first card is where the focus goes.
    let page: Namespace.ID
    let action: () -> Void
    @FocusState private var focused: Bool

    private var width: CGFloat { isWide ? Self.wide : Self.narrow }

    private var picture: URL? {
        isWide
            ? show?.backdropURL ?? item.backdropURL ?? show?.posterURL ?? item.posterURL
            : show?.posterURL ?? item.posterURL ?? item.backdropURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Button(action: action) {
                ArtworkImage(url: picture, placeholderIcon: item.placeholderIcon, title: item.cardTitle)
                    .frame(width: width, height: Self.height)
                    .overlay(alignment: .bottom) { LiveProgressBar(item: item) }
                    .watchedArtwork(item.watched, focused: focused, around: focus.around)
            }
            .buttonStyle(LampCardStyle())
            .mediaMenu(item)
            .focused($focused)
            .prefersDefaultFocus(isWide, in: page)
            .accessibilityIdentifier("card-" + item.id)
            .accessibilityLabel(item.spokenTitle)
            .accessibilityValue(item.homeFact ?? "")
            LampName(
                title: item.cardTitle, fact: item.homeFact, size: 57,
                place: CGSize(width: width, height: Self.nameHeight), shown: named
            )
        }
        .frame(width: width)
        .onChange(of: focused) { _, now in focus.changed(item, now) }
    }
}

/// A heading for VoiceOver and the tests where the page shows none.
struct SpokenHeading: View {
    let text: String
    let id: String

    var body: some View {
        Text(text)
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(Text(text))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier(id)
    }
}

extension View {
    /// Where the content of a page begins, under the system's tab bar: read
    /// once, as the bar leaves when the page scrolls (tvOS 26 has another
    /// height than 18).
    func pageTop(_ top: Binding<CGFloat>, read: Binding<Bool>) -> some View {
        onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { value in
            guard !read.wrappedValue, (100 ... 220).contains(value) else { return }
            read.wrappedValue = true
            top.wrappedValue = value
        }
    }
}
