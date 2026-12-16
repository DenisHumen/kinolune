// SPDX-License-Identifier: MPL-2.0
// TV-013: the Music tab. «Home» has the rows of the Flutter app (recently
// played, frequently played, mixes, recently added albums, artists); the
// other pills are the whole lists of albums, artists and playlists.
import PACore
import SwiftUI

struct MusicView: View {
    enum Section: String, CaseIterable {
        case home, albums, artists, playlists

        var title: String {
            switch self {
            case .home: String(localized: "Home")
            case .albums: String(localized: "Albums")
            case .artists: String(localized: "Artists")
            case .playlists: String(localized: "Playlists")
            }
        }
    }

    @EnvironmentObject private var music: MusicModel
    @EnvironmentObject private var player: MusicPlayer
    @EnvironmentObject private var router: AppRouter
    @State private var section: Section = .home

    private let columns = [GridItem(.adaptive(minimum: MusicCard.width), spacing: Theme.rowSpacing, alignment: .top)]

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 36) {
                header
                content
            }
            .padding(.horizontal, Theme.safeHorizontal)
            .padding(.vertical, Theme.safeVertical)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .v2Background()
        // What was played meanwhile is in the rows.
        .task { await music.reload() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 30) {
            Text("Music")
                .font(.system(size: 52, weight: .bold))
                .foregroundStyle(V2.palette.text)
                .accessibilityIdentifier(AppTab.music.screenID)
            if !music.isEmpty {
                HStack(spacing: 24) {
                    // As wide as it can be: Down from the tab bar comes here,
                    // not to the button that starts the music.
                    HStack(spacing: 24) {
                        ForEach(Section.allCases, id: \.self) { item in
                            Button(item.title) { section = item }
                                .buttonStyle(SectionPillStyle(selected: section == item))
                                .accessibilityIdentifier("music-section-" + item.rawValue)
                                .accessibilityAddTraits(section == item ? .isSelected : [])
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                    NowPlayingButton()
                    Button {
                        player.play(music.allTracks, shuffle: true)
                        player.showsNowPlaying = true
                    } label: {
                        Label("Shuffle all", systemImage: "shuffle").lineLimit(1)
                    }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .fixedSize()
                    .accessibilityIdentifier("music-shuffle-all")
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch music.phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 300)
        case let .failed(message):
            EmptyLibraryNote(
                title: String(localized: "The library could not be opened"), detail: message, id: "music-error"
            ) { reload() }
        case .ready where music.isEmpty:
            EmptyLibraryNote(
                title: String(localized: "No music yet"),
                detail: String(localized: "Folders with audio files are picked up by the scan."),
                id: "music-empty"
            ) { reload() }
        case .ready:
            switch section {
            case .home: home
            case .albums: grid { ForEach(music.albums) { AlbumCard(album: $0).gridCell() } }
            case .artists: grid { ForEach(music.artists) { ArtistCard(artist: $0).gridCell() } }
            case .playlists: playlists
            }
        }
    }

    private func reload() { Task { await music.reload() } }

    // MARK: Home

    @ViewBuilder
    private var home: some View {
        if !music.recentlyPlayed.isEmpty {
            albumRow("Recently played", "row-music-recent", music.recentlyPlayed)
        }
        if !music.frequentlyPlayed.isEmpty {
            VStack(alignment: .leading, spacing: 16) {
                Text("Frequently played")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(V2.palette.text.opacity(0.9))
                    .accessibilityIdentifier("row-music-frequent")
                let tracks = Array(music.frequentlyPlayed.prefix(6))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 40), GridItem(.flexible())], spacing: 6) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(track: track) {
                            player.play(tracks, index: index, source: String(localized: "Frequently played"))
                        }
                    }
                }
                .focusSection()
            }
        }
        if !music.mixes.isEmpty {
            MusicRow(title: String(localized: "Mixes"), id: "row-music-mixes", items: music.mixes) { mix in
                MusicCard(
                    id: "mix-card-" + mix.key, title: mix.displayTitle,
                    subtitle: String(localized: "\(mix.trackIds.count) tracks"), artwork: mix.artwork
                ) { router.open(.mix(key: mix.key)) }
            }
        }
        if !music.recentlyAdded.isEmpty {
            albumRow("Recently added albums", "row-music-added", music.recentlyAdded)
        }
        if !music.artists.isEmpty {
            MusicRow(
                title: String(localized: "Artists"), id: "row-music-artists",
                // The artists one has most of.
                items: Array(music.artists.sorted { $0.trackIds.count > $1.trackIds.count }.prefix(20))
            ) { ArtistCard(artist: $0) }
        }
    }

    private func albumRow(_ title: String.LocalizationValue, _ id: String, _ albums: [MusicAlbumInfo]) -> some View {
        MusicRow(title: String(localized: title), id: id, items: albums) { AlbumCard(album: $0) }
    }

    // MARK: Lists

    private func grid(@ViewBuilder _ cards: () -> some View) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 60) { cards() }
            .padding(.top, 16)
            .focusSection()
    }

    @ViewBuilder
    private var playlists: some View {
        if music.playlists.isEmpty {
            Text("No playlists yet")
                .font(.body)
                .foregroundStyle(V2.palette.textMuted)
                .accessibilityIdentifier("music-no-playlists")
        } else {
            grid {
                ForEach(music.playlists) { list in
                    MusicCard(
                        id: "playlist-card-\(list.id)", title: list.name,
                        subtitle: [list.server, String(localized: "\(Int(list.trackCount)) tracks")]
                            .compactMap { $0 }.joined(separator: " · "),
                        artwork: nil
                    ) { router.open(.playlist(id: list.id)) }
                        .gridCell()
                }
            }
        }
    }
}

private extension View {
    /// The cells are a little wider than the cards: in line with the title.
    func gridCell() -> some View { frame(maxWidth: .infinity, alignment: .leading) }
}

/// A pill of a row of sections: the chosen one is filled, the focused one
/// has the focus colours.
struct SectionPillStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, selected: selected) }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let p = V2.palette
            configuration.label
                .font(.system(size: 28, weight: .semibold))
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(focused ? p.focusLabel : selected ? p.text : p.textMuted)
                .padding(.horizontal, 30)
                .padding(.vertical, 16)
                .background(Capsule().fill(focused ? p.focusFill : selected ? p.surfaceRaised : .clear))
                .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
