// SPDX-License-Identifier: MPL-2.0
// TV-013: the pages of an album, a playlist, a mix and an artist. The first
// three are the cover with the buttons on the left, which stays, and the
// tracks on the right, as Apple's Music app does it on the TV.
import PACore
import SwiftUI

struct AlbumPage: View {
    let key: String
    @EnvironmentObject private var music: MusicModel

    var body: some View {
        if let album = music.album(key) {
            TrackListPage(
                title: album.displayTitle,
                subtitle: album.displayArtist,
                facts: [
                    album.year.map(String.init),
                    String(localized: "\(album.trackIds.count) tracks"),
                    minutes(album.durationMs),
                    album.format,
                ],
                artwork: album.artwork, seed: album.key,
                artist: music.artist(named: album.artist),
                tracks: music.tracks(album.trackIds),
                style: .album(artist: album.artist, discs: album.multiDisc)
            )
        } else {
            MusicGone()
        }
    }
}

struct MixPage: View {
    let key: String
    @EnvironmentObject private var music: MusicModel

    var body: some View {
        if let mix = music.mix(key) {
            TrackListPage(
                title: mix.displayTitle, subtitle: nil,
                facts: [String(localized: "\(mix.trackIds.count) tracks")],
                artwork: mix.artwork, seed: mix.key, tracks: music.tracks(mix.trackIds)
            )
        } else {
            MusicGone()
        }
    }
}

struct PlaylistPage: View {
    let id: Int64
    @EnvironmentObject private var music: MusicModel
    @State private var tracks: [MusicTrackInfo]?

    var body: some View {
        ZStack {
            if let list = music.playlist(id) {
                if let tracks {
                    TrackListPage(
                        title: list.name, subtitle: list.server,
                        facts: [
                            String(localized: "\(tracks.count) tracks"),
                            minutes(tracks.compactMap(\.durationMs).reduce(0, +)),
                        ],
                        artwork: tracks.lazy.compactMap(\.artwork).first, seed: "playlist-\(id)", tracks: tracks
                    )
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity).v2Background()
                }
            } else {
                MusicGone()
            }
        }
        .task(id: id) { tracks = await music.playlistTracks(id) }
    }
}

/// "48 min", nil for nothing.
private func minutes(_ ms: Int64) -> String? {
    ms > 0 ? String(localized: "\(max(1, Int((ms + 30000) / 60000))) min") : nil
}

/// The page was open while its album left the library.
private struct MusicGone: View {
    var body: some View {
        Text("This is no longer in the library")
            .font(.body)
            .foregroundStyle(V2.palette.textMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .focusable()
            .v2Background()
    }
}

struct TrackListPage: View {
    enum Style: Equatable {
        /// Numbers; the artist only where it is another one.
        case album(artist: String?, discs: Bool)
        /// Covers and artists.
        case mixed
    }

    let title: String
    let subtitle: String?
    let facts: [String?]
    let artwork: String?
    let seed: String
    var artist: MusicArtistInfo?
    let tracks: [MusicTrackInfo]
    var style: Style = .mixed
    @EnvironmentObject private var player: MusicPlayer
    @EnvironmentObject private var router: AppRouter
    @State private var tint: Color?
    @FocusState private var playFocused: Bool

    private static let coverWidth: CGFloat = 480
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        HStack(alignment: .top, spacing: 80) {
            side
                .frame(width: Self.coverWidth, alignment: .leading)
                .focusSection()
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 4) { list }
                    .padding(.horizontal, 24)
                    .padding(.vertical, Theme.safeVertical)
            }
            .focusSection()
        }
        .padding(.leading, Theme.safeHorizontal)
        .padding(.trailing, Theme.safeHorizontal - 24)
        .v2Background(tint: tint)
        .task(id: artwork) {
            tint = await ArtworkTint.shared.tint(for: MusicArtwork.url(artwork))?.color ?? musicTint(seed)
        }
        .defaultFocus($playFocused, true)
    }

    private var side: some View {
        VStack(alignment: .leading, spacing: 0) {
            CoverArt(reference: artwork, seed: seed)
                .frame(width: Self.coverWidth, height: Self.coverWidth)
                .clipShape(RoundedRectangle(cornerRadius: V2.artRadius, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 30, y: 16)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(p.text)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .padding(.top, 30)
                .accessibilityIdentifier("music-title")
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 30, weight: .medium))
                    .foregroundStyle(p.accent2)
                    .lineLimit(1)
                    .padding(.top, 6)
            }
            Text(facts.compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 23))
                .foregroundStyle(p.textMuted)
                .lineLimit(2)
                .padding(.top, 10)
            HStack(spacing: 20) {
                Button { start() } label: { Label("Listen", systemImage: "play.fill").lineLimit(1) }
                    .buttonStyle(PillButtonStyle(kind: .primary))
                    .focused($playFocused)
                    .accessibilityIdentifier("music-play")
                Button { start(shuffle: true) } label: { Image(systemName: "shuffle") }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("music-shuffle")
                    .accessibilityLabel("Shuffle")
            }
            .fixedSize()
            .disabled(tracks.isEmpty)
            .padding(.top, 30)
            if let artist {
                Button("Go to artist") { router.open(.artist(key: artist.key)) }
                    .buttonStyle(SectionPillStyle(selected: false))
                    // Its text in line with the rest of the column.
                    .padding(.leading, -30)
                    .padding(.top, 14)
                    .accessibilityIdentifier("music-go-artist")
            }
        }
        .padding(.top, Theme.safeVertical)
    }

    @ViewBuilder
    private var list: some View {
        ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
            if case .album(_, true) = style, index == 0 || tracks[index - 1].disc != track.disc {
                Text("Disc \(Int(track.disc))")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(p.textMuted)
                    .padding(.leading, 24)
                    .padding(.top, index == 0 ? 0 : 24)
            }
            switch style {
            case let .album(artist, _):
                TrackRow(track: track, number: track.number ?? Int64(index + 1), showsArtist: track.artist != artist) {
                    start(at: index)
                }
            case .mixed:
                TrackRow(track: track) { start(at: index) }
            }
        }
    }

    /// The tracks go on from the one chosen; on the one that plays, Select
    /// opens the player.
    private func start(at index: Int = 0, shuffle: Bool = false) {
        guard tracks.indices.contains(index) else { return }
        if shuffle || player.current?.id != tracks[index].id || !player.playing {
            player.play(tracks, index: index, shuffle: shuffle, source: title)
        }
        player.showsNowPlaying = true
    }
}

// MARK: - Artist

struct ArtistPage: View {
    let key: String
    @EnvironmentObject private var music: MusicModel
    @EnvironmentObject private var player: MusicPlayer
    @State private var tint: Color?

    private static let popularCount = 8

    var body: some View {
        if let artist = music.artist(key) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 44) {
                    header(artist)
                    if !artist.albumKeys.isEmpty {
                        MusicRow(title: String(localized: "Albums"), id: "row-artist-albums", items: music.albums(artist.albumKeys)) {
                            AlbumCard(album: $0, showsYear: true)
                        }
                    }
                    popular(artist)
                    if !artist.appearsOnKeys.isEmpty {
                        MusicRow(title: String(localized: "Appears on"), id: "row-artist-appears", items: music.albums(artist.appearsOnKeys)) {
                            AlbumCard(album: $0)
                        }
                    }
                }
                .padding(.horizontal, Theme.safeHorizontal)
                .padding(.vertical, Theme.safeVertical)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .v2Background(tint: tint)
            .task(id: artist.artwork) {
                tint = await ArtworkTint.shared.tint(for: MusicArtwork.url(artist.artwork))?.color ?? musicTint(artist.key)
            }
        } else {
            MusicGone()
        }
    }

    private func header(_ artist: MusicArtistInfo) -> some View {
        HStack(spacing: 48) {
            CoverArt(reference: artist.artwork, seed: artist.key)
                .frame(width: 260, height: 260)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 26) {
                Text(artist.name)
                    .font(.system(size: 60, weight: .bold))
                    .foregroundStyle(V2.palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityIdentifier("music-title")
                HStack(spacing: 20) {
                    Button { start(artist) } label: { Label("Listen", systemImage: "play.fill") }
                        .buttonStyle(PillButtonStyle(kind: .primary))
                        .accessibilityIdentifier("music-play")
                    Button { start(artist, shuffle: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        .accessibilityIdentifier("music-shuffle")
                }
            }
            Spacer(minLength: 0)
        }
        .focusSection()
    }

    private func popular(_ artist: MusicArtistInfo) -> some View {
        let tracks = music.tracks(artist.trackIds)
        return VStack(alignment: .leading, spacing: 16) {
            Text("Popular")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(V2.palette.text.opacity(0.9))
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 40), GridItem(.flexible())], spacing: 6) {
                ForEach(Array(tracks.prefix(Self.popularCount).enumerated()), id: \.offset) { index, track in
                    TrackRow(track: track, showsArtist: false, linksArtist: false) {
                        player.play(tracks, index: index, source: artist.name)
                        player.showsNowPlaying = true
                    }
                }
            }
            .focusSection()
        }
    }

    private func start(_ artist: MusicArtistInfo, shuffle: Bool = false) {
        player.play(music.tracks(artist.trackIds), shuffle: shuffle, source: artist.name)
        player.showsNowPlaying = true
    }
}
