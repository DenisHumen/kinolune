// SPDX-License-Identifier: MPL-2.0
// TV-019: the one line of facts of Detail — kind, year, length, the age
// rating, the ratings of the services the library knows (words, no logos of
// the services), genres — and the overview: a few lines at most, «More» opens
// the whole text over the page. DSN-055: plain text over the picture, only
// the age rating has a frame.
import SwiftUI

/// The average rating of an item at one service.
struct TVRating: Hashable, Sendable {
    /// The core's slug of the service (`tmdb`, `anilist`, …).
    var provider: String
    /// 0–10.
    var value: Double
    var votes: Int?

    /// The service as people write it (the same names as in the Flutter
    /// app's `ratingSourceLabel`).
    var service: String {
        switch provider {
        case "tmdb": "TMDB"
        case "imdb": "IMDb"
        case "mal": "MAL"
        case "shikimori": "Shikimori"
        case "anilist": "AniList"
        case "kitsu": "Kitsu"
        default: provider.uppercased()
        }
    }

    /// "7.8", with the decimal separator of `locale`.
    func valueText(locale: Locale = .current) -> String {
        value.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }
}

/// What Detail shows about an item besides the item itself.
struct ItemFacts: Equatable, Sendable {
    var ratings: [TVRating] = []
    /// The age rating as a badge writes it: "PG-13", "16+".
    var age: String?

    /// A bare age ("16", as Germany writes it) reads as a number on its own:
    /// on the badge it is "16+".
    static func ageBadge(_ label: String) -> String? {
        let text = label.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return text.allSatisfy(\.isNumber) ? text + "+" : text
    }
}

// MARK: - Facts

/// `★ TMDB 7.8`.
struct RatingText: View {
    let rating: TVRating

    var body: some View {
        HStack(spacing: 8) {
            // DSN-051: the accent means «act» or «selected»; the star takes
            // the colour of the text.
            Image(systemName: "star.fill")
                .font(.system(size: 21, weight: .semibold))
            Text(verbatim: rating.service + " " + rating.valueText())
        }
        .font(.system(size: 29))
        .foregroundStyle(V2.palette.text)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(rating.service) rating \(rating.valueText()) of 10"))
    }
}

/// The age rating, set apart from the round facts as ratings on posters are.
struct AgeFrame: View {
    let label: String

    var body: some View {
        Text(verbatim: label)
            .font(.system(size: 23, weight: .semibold))
            .foregroundStyle(V2.palette.text)
            .padding(.horizontal, 10)
            .frame(height: 36)
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(V2.palette.accent2, lineWidth: 2)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Age rating \(label)"))
    }
}

/// Every fact on one line: what does not fit is left out, genres first.
struct DetailFactsRow: View {
    /// Kind, year, length.
    let facts: [String]
    let details: ItemFacts
    let genres: [String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(Self.genreCounts(genres.count)), id: \.self) { count in
                row(genres: Array(genres.prefix(count)), ratings: details.ratings)
            }
            row(genres: [], ratings: Array(details.ratings.prefix(2)))
            row(genres: [], ratings: Array(details.ratings.prefix(1)))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("detail-facts")
    }

    /// Three genres at most, then fewer.
    static func genreCounts(_ count: Int) -> [Int] {
        Array((0 ... min(3, count)).reversed())
    }

    /// DSN-051: kind, year, length and genres are one line of text, as in
    /// Apple's TV app; only the age rating and the ratings are badges.
    private func row(genres: [String], ratings: [TVRating]) -> some View {
        HStack(spacing: 18) {
            let text = (facts + genres).joined(separator: " · ")
            if !text.isEmpty {
                Text(verbatim: text)
                    .font(.system(size: 29))
                    .foregroundStyle(V2.palette.text)
            }
            if let age = details.age { AgeFrame(label: age) }
            ForEach(ratings, id: \.provider) { RatingText(rating: $0) }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

// MARK: - Overview

/// The overview of Detail: up to `lines` lines. A longer one is a button that
/// ends in «More» and opens the whole text; a short one takes no focus.
struct DetailOverview: View {
    static let width: CGFloat = 900

    let title: String
    let text: String
    var lines = 3

    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
    @State private var open = false

    private var truncated: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        Group {
            if truncated {
                Button { open = true } label: {
                    HStack(alignment: .lastTextBaseline, spacing: 20) {
                        preview
                        Text("More")
                            .font(.system(size: 29, weight: .semibold))
                            .fixedSize()
                    }
                    .frame(width: Self.width, alignment: .leading)
                }
                .buttonStyle(OverviewButtonStyle())
                .accessibilityIdentifier("detail-overview")
                .accessibilityLabel(text)
                .accessibilityHint(Text("Opens the whole text"))
            } else {
                preview
                    .foregroundStyle(V2.palette.text)
                    .accessibilityIdentifier("detail-overview")
            }
        }
        // Measured at one width whether «More» is there or not, so the
        // answer does not change when the button appears.
        .background(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                measure($shownHeight).lineLimit(lines)
                measure($fullHeight)
            }
            .frame(width: Self.width, alignment: .topLeading)
            .hidden()
            .accessibilityHidden(true)
        }
        .fullScreenCover(isPresented: $open) {
            OverviewSheet(title: title, text: text) { open = false }
        }
    }

    private var preview: some View {
        Text(text)
            .font(.system(size: 29))
            .lineLimit(lines)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: Self.width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func measure(_ height: Binding<CGFloat>) -> some View {
        Text(text)
            .font(.system(size: 29))
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height.wrappedValue = $0 }
    }
}

/// The overview as a button: plain text until focused, then a white plate
/// that reaches a little past the text, so the text itself never moves.
private struct OverviewButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        OverviewButtonBody(configuration: configuration)
    }
}

private struct OverviewButtonBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var focused

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Look.rowRadius, style: .continuous)
        configuration.label
            .foregroundStyle(focused ? p.focusLabel : p.text)
            .background {
                shape.fill(p.focusFill.opacity(focused ? 1 : 0))
                    .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 10)
                    .padding(.horizontal, -22)
                    .padding(.vertical, -12)
            }
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.2), value: focused)
    }
}

/// The whole overview on a glass panel over the page. Back or Select closes
/// it; Up and Down scroll a text taller than the screen.
struct OverviewSheet: View {
    let title: String
    let text: String
    let close: () -> Void

    static let maxTextHeight: CGFloat = 640
    private static let step: CGFloat = 240

    @State private var height: CGFloat = 0
    @State private var offset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var p: RedesignPalette { V2.palette }
    private var viewport: CGFloat { min(height, Self.maxTextHeight) }
    private var lastOffset: CGFloat { max(0, height - Self.maxTextHeight) }

    var body: some View {
        Button(action: close) {
            VStack(alignment: .leading, spacing: 28) {
                Text(title)
                    .font(.system(size: 48, weight: .bold))
                    .foregroundStyle(p.text)
                    .lineLimit(2)
                Text(text)
                    .font(.system(size: 32))
                    .lineSpacing(8)
                    .foregroundStyle(p.text.opacity(0.9))
                    .multilineTextAlignment(.leading)
                    .frame(width: 1180, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                    .offset(y: -offset)
                    .frame(height: height == 0 ? nil : viewport, alignment: .top)
                    .clipped()
                    .mask { fade }
            }
            .padding(60)
            .glass(.thick)
        }
        .buttonStyle(OverviewSheetStyle())
        .accessibilityIdentifier("overview-full")
        .accessibilityLabel(Text(verbatim: "\(title). \(text)"))
        .onMoveCommand { direction in
            switch direction {
            case .down: scroll(to: offset + Self.step)
            case .up: scroll(to: offset - Self.step)
            default: break
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            p.bg.opacity(0.6).ignoresSafeArea()
        }
    }

    private func scroll(to target: CGFloat) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            offset = min(lastOffset, max(0, target))
        }
    }

    /// The edge behind which there is more text fades out.
    private var fade: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [offset > 1 ? .clear : .black, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 50)
            Color.black
            LinearGradient(colors: [.black, offset < lastOffset - 1 ? .clear : .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 50)
        }
    }
}

/// The panel is one quiet button: no lift, it fills the screen already.
private struct OverviewSheetStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.85 : 1)
    }
}
