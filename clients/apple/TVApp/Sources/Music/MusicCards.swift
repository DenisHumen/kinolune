// SPDX-License-Identifier: MPL-2.0
// TV-013: pieces of the Music screens — square album cards, round artist
// cards, track rows with Play Next / Add to Queue on a long press, the
// button of what plays now and its short announcement on other screens.
import PACore
import SwiftUI

/// A stable warm colour for art that is not there.
func musicTint(_ seed: String) -> Color {
    let p = V2.palette
    let roles = [p.accent, p.accent2, p.accentPressed, p.textMuted]
    return roles[seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % roles.count]
}

struct CoverArt: View {
    let reference: String?
    let seed: String
    /// Set on the placeholder; nil shows the note.
    var title: String?
    var icon = PaIcon.music

    var body: some View {
        ArtworkImage(url: MusicArtwork.url(reference), placeholderIcon: icon, title: title, tint: musicTint(seed))
    }
}

/// A square cover with two lines under it.
struct MusicCard: View {
    static let width: CGFloat = 260

    let id: String
    let title: String
    let subtitle: String?
    let artwork: String?
    var round = false
    var icon = PaIcon.music
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: round ? .center : .leading, spacing: 22) {
            if round {
                Button(action: action) { art.clipShape(Circle()) }
                    .buttonStyle(RoundCardStyle())
                    .modifier(CardFocusID(id: id, label: title, focused: $focused))
            } else {
                Button(action: action) { art }
                    .buttonStyle(.card)
                    .modifier(CardFocusID(id: id, label: [title, subtitle].compactMap { $0 }.joined(separator: ", "), focused: $focused))
            }
            CardCaption(title: title, subtitle: subtitle, focused: focused)
        }
        .frame(width: Self.width)
    }

    private var art: some View {
        CoverArt(reference: artwork, seed: id, title: round ? nil : title, icon: icon)
            .frame(width: Self.width, height: Self.width)
    }
}

private struct CardFocusID: ViewModifier {
    let id: String
    let label: String
    let focused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        content.focused(focused).accessibilityIdentifier(id).accessibilityLabel(label)
    }
}

/// The system card is a rectangle; a round one lifts by itself.
private struct RoundCardStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Lift(configuration: configuration) }

    private struct Lift: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .overlay(Circle().strokeBorder(V2.palette.text.opacity(focused ? 0.9 : 0), lineWidth: reduceMotion ? 6 : 0))
                .scaleEffect(reduceMotion ? 1 : configuration.isPressed ? 1.03 : focused ? 1.1 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 26, y: 18)
                .animation(.spring(response: 0.3, dampingFraction: 0.72), value: focused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

/// A titled horizontal row of cards.
struct MusicRow<Item: Identifiable, Card: View>: View {
    let title: String
    let id: String
    let items: [Item]
    @ViewBuilder let card: (Item) -> Card

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(V2.palette.text.opacity(0.9))
                .accessibilityIdentifier(id)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: Theme.rowSpacing) {
                    ForEach(items) { card($0) }
                }
                .padding(.vertical, 30)
                .padding(.horizontal, Theme.safeHorizontal)
            }
            .scrollClipDisabled()
            .padding(.horizontal, -Theme.safeHorizontal)
            .focusSection()
        }
    }
}

struct AlbumCard: View {
    let album: MusicAlbumInfo
    /// On the artist's page the year says more than the artist.
    var showsYear = false
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        MusicCard(
            id: "album-card-" + album.key, title: album.displayTitle,
            subtitle: showsYear ? album.year.map(String.init) : album.displayArtist,
            artwork: album.artwork
        ) { router.open(.album(key: album.key)) }
    }
}

struct ArtistCard: View {
    let artist: MusicArtistInfo
    @EnvironmentObject private var router: AppRouter

    var body: some View {
        MusicCard(id: "artist-card-" + artist.key, title: artist.name, subtitle: nil, artwork: artist.artwork, round: true) {
            router.open(.artist(key: artist.key))
        }
    }
}

// MARK: - Tracks

/// A line of a track list. Select plays the list from here.
struct TrackRow: View {
    let track: MusicTrackInfo
    /// The number in front; nil shows the cover (playlists, mixes).
    var number: Int64?
    /// The artist under the title: where not every track has the same.
    var showsArtist = true
    /// Leads to the artist from the menu (not on the artist's own page).
    var linksArtist = true
    let action: () -> Void
    @EnvironmentObject private var player: MusicPlayer
    @EnvironmentObject private var music: MusicModel
    @EnvironmentObject private var router: AppRouter

    private var isCurrent: Bool { player.current?.id == track.id }

    var body: some View {
        Button(action: action) {
            TrackLine(track: track, number: number, showsArtist: showsArtist, current: isCurrent, playing: player.playing)
        }
        .buttonStyle(TrackRowStyle())
        .contextMenu {
            Button("Play next") { player.enqueue([track], next: true) }
            Button("Add to queue") { player.enqueue([track], next: false) }
            if linksArtist, let artist = music.artist(named: track.artist) {
                Button("Go to artist") { router.open(.artist(key: artist.key)) }
            }
        }
        .accessibilityIdentifier("track-" + track.id)
        .accessibilityLabel([track.title, track.artist].compactMap { $0 }.joined(separator: ", "))
        .accessibilityValue(isCurrent ? String(localized: "Now playing") : "")
    }
}

private struct TrackLine: View {
    let track: MusicTrackInfo
    let number: Int64?
    let showsArtist: Bool
    let current: Bool
    let playing: Bool
    @Environment(\.isFocused) private var focused

    private var p: RedesignPalette { V2.palette }

    var body: some View {
        HStack(spacing: 24) {
            ZStack {
                if number == nil {
                    CoverArt(reference: track.artwork, seed: track.albumKey)
                        .frame(width: 64, height: 64)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .opacity(current ? 0.35 : 1)
                }
                if current {
                    PlayingMark(playing: playing)
                        .foregroundStyle(focused ? p.focusLabel : p.accent2)
                } else if let number {
                    Text(String(number))
                        .font(.system(size: 26, weight: .medium).monospacedDigit())
                        .foregroundStyle(focused ? p.focusLabel.opacity(0.7) : p.textMuted)
                }
            }
            .frame(width: 64)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title)
                    .font(.system(size: 30, weight: current ? .bold : .medium))
                    .foregroundStyle(focused ? p.focusLabel : current ? p.accent2 : p.text)
                if showsArtist, let artist = track.artist {
                    Text(artist)
                        .font(.system(size: 23))
                        .foregroundStyle(focused ? p.focusLabel.opacity(0.7) : p.textMuted)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 20)
            if let duration = track.durationMs {
                Text(TimeText.clock(UInt64(max(0, duration))))
                    .font(.system(size: 25).monospacedDigit())
                    .foregroundStyle(focused ? p.focusLabel.opacity(0.7) : p.textMuted)
            }
        }
    }
}

/// Bars that move while the track sounds.
struct PlayingMark: View {
    let playing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "waveform")
            .font(.system(size: 30, weight: .semibold))
            .symbolEffect(.variableColor.iterative, isActive: playing && !reduceMotion)
            .opacity(playing ? 1 : 0.6)
    }
}

struct TrackRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
                .frame(minHeight: 84)
                .background {
                    RoundedRectangle(cornerRadius: V2.artRadius, style: .continuous)
                        .fill(V2.palette.focusFill)
                        .opacity(focused ? 1 : 0)
                }
                .scaleEffect(focused && !reduceMotion ? (configuration.isPressed ? 1 : 1.02) : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

// MARK: - What plays now

/// The way back to Now Playing, on the Music screen.
struct NowPlayingButton: View {
    @EnvironmentObject private var player: MusicPlayer

    var body: some View {
        if let track = player.current {
            Button { player.showsNowPlaying = true } label: {
                HStack(spacing: 18) {
                    PlayingMark(playing: player.playing)
                    Text(track.title).lineLimit(1)
                }
                .frame(maxWidth: 460)
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(PillButtonStyle(kind: .secondary))
            .accessibilityIdentifier("music-now-playing")
            .accessibilityLabel(String(localized: "Now playing") + ": " + track.title)
        }
    }
}

/// A few seconds of «what plays» after the remote or the next track changed
/// it. Takes no focus.
struct MusicAnnouncement: View {
    @EnvironmentObject private var player: MusicPlayer
    @State private var visible = false
    private var p: RedesignPalette { V2.palette }

    var body: some View {
        ZStack {
            if visible, !player.showsNowPlaying, let track = player.current {
                HStack(spacing: 22) {
                    CoverArt(reference: track.artwork, seed: track.albumKey)
                        .frame(width: 84, height: 84)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(track.title)
                            .font(.system(size: 27, weight: .semibold))
                            .foregroundStyle(p.text)
                        Text(player.errorText ?? track.artist ?? "")
                            .font(.system(size: 23))
                            .foregroundStyle(p.textMuted)
                    }
                    .lineLimit(player.errorText == nil ? 1 : 3)
                    .frame(maxWidth: 520, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: player.errorText != nil ? "exclamationmark.triangle.fill"
                        : player.playing ? "play.fill" : "pause.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(p.accent2)
                }
                .padding(18)
                .padding(.trailing, 14)
                .glass(.regular, cornerRadius: 34)
                .transition(.opacity.combined(with: .offset(y: 12)))
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("music-announcement")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .padding(.horizontal, Theme.safeHorizontal)
        .padding(.vertical, Theme.safeVertical)
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.25), value: visible)
        .task(id: player.announcements) {
            guard player.announcements > 0 else { return }
            visible = true
            try? await Task.sleep(for: .seconds(player.errorText == nil ? 4 : 8))
            if !Task.isCancelled { visible = false }
        }
    }
}
