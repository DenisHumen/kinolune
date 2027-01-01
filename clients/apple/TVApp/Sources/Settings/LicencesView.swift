// SPDX-License-Identifier: MPL-2.0
// BUG-734: Settings → About → Licences: whose data the app shows, the LGPL
// libraries, the other open-source code; Select opens the text.
import SwiftUI

struct LicencesView: View {
    @EnvironmentObject private var router: AppRouter
    @State private var notices: LicenceNotices?

    var body: some View {
        List {
            // No logos: design/LICENSES.md has none of them cleared yet.
            Section("Data and pictures") {
                source("TMDB", "themoviedb.org", TMDB.notice, id: "licences-tmdb")
                source("TVmaze", "tvmaze.com", String(localized: "Episodes of daily shows, CC BY-SA 4.0"), id: "licences-tvmaze")
                source("Wikidata, Wikipedia", "wikidata.org", String(localized: "Rare films and series, CC0 and CC BY-SA 4.0"),
                       id: "licences-wikimedia")
                source("Fanart.tv", "fanart.tv", String(localized: "Logos and clear art; the rights stay with their artists"),
                       id: "licences-fanart")
                source("MusicBrainz", "musicbrainz.org",
                       String(localized: "Albums and artists, CC0; genres, CC BY-NC-SA 3.0; covers from the Cover Art Archive"),
                       id: "licences-musicbrainz")
                source("Twitch", "twitch.tv", String(localized: "A trademark of Twitch Interactive, Inc. Kinolune is not affiliated with Twitch."),
                       id: "licences-twitch")
            }
            if let notices {
                Section("Libraries under the LGPL") { ForEach(notices.libraries) { row($0) } }
                Section("Open-source code") { ForEach(notices.others) { row($0) } }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Licences")
        .accessibilityIdentifier("screen-licences")
        .v2Background()
        .task {
            if notices == nil { notices = await Task.detached { LicenceNotices.load() }.value }
        }
    }

    private func row(_ notice: LicenceNotice) -> some View {
        Button { router.open(.licence(id: notice.id), in: .settings) } label: {
            LabeledContent(notice.title, value: notice.licence)
        }
        .accessibilityIdentifier("licence-" + notice.id)
    }

    private func source(_ name: String, _ site: String, _ words: String, id: String) -> some View {
        // Focusable like the rows of Status; nothing happens on Select.
        Button {} label: {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(name, value: site)
                Text(words).font(.system(size: 25)).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier(id)
    }
}

enum TMDB {
    /// The sentence the API terms ask for (docs/legal/providers.md).
    static var notice: String {
        String(localized: "This product uses the TMDB API but is not endorsed or certified by TMDB.")
    }
}

/// The text of one notice.
struct LicenceTextView: View {
    let id: String
    @State private var title = ""
    @State private var blocks: [String]?

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.system(size: 52, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                    .padding(.bottom, 24)
                    .accessibilityIdentifier("licence-title")
                if let blocks {
                    ForEach(blocks.indices, id: \.self) { index in
                        LicenceBlock(text: blocks[index]).accessibilityIdentifier("licence-text-\(index)")
                    }
                } else {
                    ProgressView()
                }
            }
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: 1400, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .v2Background()
        .task {
            guard blocks == nil else { return }
            let read = await Task.detached { [id] in
                LicenceNotices.load().find(id).map { ($0.title, LicenceText.blocks($0.text())) }
            }.value
            title = read?.0 ?? ""
            blocks = read?.1 ?? []
        }
    }
}

/// A piece of the text that takes the focus, so the page scrolls.
private struct LicenceBlock: View {
    let text: String
    @FocusState private var focused: Bool

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 25))
            .foregroundStyle(focused ? V2.palette.text : V2.palette.textMuted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .focusable()
            .focused($focused)
    }
}
