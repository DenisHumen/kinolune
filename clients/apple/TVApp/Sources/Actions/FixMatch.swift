// SPDX-License-Identifier: MPL-2.0
// TV-026: «Fix Match»: what the title may be, and a search when nothing
// fits. One press takes a result, here and on the other devices.
import SwiftUI

/// A film or a show the files may be.
struct FixOption: Equatable, Identifiable, Sendable {
    var provider: String
    var kind: String
    var code: String
    var title: String
    var year: Int?
    var poster: URL?
    var series: Bool
    /// The library shows this one now.
    var current: Bool

    var id: String { [provider, kind, code].joined(separator: ":") }
    var subtitle: String {
        [year.map { String($0) }, series ? String(localized: "Show") : String(localized: "Movie")]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

/// The open sheet.
struct FixQuestion: Equatable {
    enum State: Equatable { case looking, done, failed }

    var item: TVItem
    var options: [FixOption] = []
    var state = State.looking
}

struct FixSheet: View {
    @ObservedObject var media: MediaActions
    let fix: FixQuestion
    @State private var text = ""
    @FocusState private var focused: String?

    private static let posters: CGFloat = 220

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            Text("What is it really?")
                .font(.system(size: 46, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier("fix-title")
            TextField("Title, year or link", text: $text)
                .autocorrectionDisabled()
                .onSubmit { media.searchFix(text) }
                .focused($focused, equals: "search")
                .accessibilityIdentifier("fix-search")
            results.frame(height: 480, alignment: .topLeading)
            Button("Cancel", role: .cancel) { media.closeFix() }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .accessibilityIdentifier("fix-cancel")
        }
        .padding(.vertical, 60)
        .padding(.horizontal, 90)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(V2.palette.bg.ignoresSafeArea())
        .onAppear { text = fix.item.cardTitle }
        .onChange(of: fix.options.first?.id) { _, first in
            if let first { focused = first }
        }
    }

    @ViewBuilder
    private var results: some View {
        if !fix.options.isEmpty {
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(fix.options) { option in card(option) }
                }
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
            .focusSection()
        } else if fix.state == .looking {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text(fix.state == .failed ? "Could not search" : "Nothing found")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(V2.palette.text)
                Text(fix.state == .failed ? "Check the connection and try again." : "Try another title, or add the year.")
                    .font(.system(size: 28))
                    .foregroundStyle(V2.palette.accent2)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("fix-empty")
        }
    }

    private func card(_ option: FixOption) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { media.choose(option) } label: {
                ArtworkImage(url: option.poster, placeholderIcon: option.series ? .tvShow : .movie, title: option.title)
                    .frame(width: Self.posters, height: Self.posters * 1.5)
                    .overlay(alignment: .topTrailing) {
                        if option.current {
                            PaIcon.check.image().resizable().scaledToFit()
                                .frame(width: 26, height: 26)
                                .padding(10)
                                .background(V2.palette.bg.opacity(0.85), in: Circle())
                                .padding(12)
                        }
                    }
            }
            .buttonStyle(LampCardStyle.poster)
            .focused($focused, equals: option.id)
            .accessibilityIdentifier("fix-" + option.id)
            .accessibilityLabel([option.title, option.subtitle].joined(separator: ", "))
            .accessibilityAddTraits(option.current ? .isSelected : [])
            CardCaption(title: option.title, subtitle: option.subtitle, focused: focused == option.id)
                .padding(.top, 22)
        }
        .frame(width: Self.posters)
    }
}
