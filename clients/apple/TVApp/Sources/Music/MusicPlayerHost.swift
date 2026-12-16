// SPDX-License-Identifier: MPL-2.0
// TV-013: the music player around the tabs: the full-screen player, the
// announcement over other screens, Play/Pause of the remote, and how a
// video asks for silence.
import SwiftUI

private struct VideoStartedKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    /// Called by the video player when it opens.
    var videoStarted: @MainActor () -> Void {
        get { self[VideoStartedKey.self] }
        set { self[VideoStartedKey.self] = newValue }
    }
}

private struct MusicPlayerHost: ViewModifier {
    @ObservedObject var player: MusicPlayer

    func body(content: Content) -> some View {
        content
            .overlay { MusicAnnouncement() }
            .modifier(PlayPauseCommand(player: player))
            .fullScreenCover(isPresented: $player.showsNowPlaying) {
                NowPlayingView().environmentObject(player)
            }
    }
}

/// Only while there is music: otherwise the button is left to the system.
private struct PlayPauseCommand: ViewModifier {
    @ObservedObject var player: MusicPlayer

    func body(content: Content) -> some View {
        content.onPlayPauseCommand(perform: player.isActive ? { player.togglePlayPause() } : nil)
    }
}

extension View {
    func musicPlayer(_ player: MusicPlayer) -> some View { modifier(MusicPlayerHost(player: player)) }
}
