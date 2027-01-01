// SPDX-License-Identifier: MPL-2.0
// TV-013: the music and the system: the audio session (other apps stop,
// interruptions and a lost output pause), Now Playing (Control Center, the
// remote on a phone) and its commands.
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class MusicSystemControls {
    weak var player: MusicPlayer?
    private var active = false
    private var observers: [NSObjectProtocol] = []
    private var targets: [(MPRemoteCommand, Any)] = []
    private var resumeAfterInterruption = false
    private var artwork: (url: URL, value: MPMediaItemArtwork)?
    /// What the system was told last: it counts the time on by itself.
    private var published: (positionMs: Int64, at: Date, playing: Bool, track: String?)?

    nonisolated init() {}

    func activate() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? session.setActive(true)
        guard !active else { return }
        active = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: .main
            ) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                    .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
                let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                    .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
                MainActor.assumeIsolated { self?.interrupted(type, resume: options.contains(.shouldResume)) }
            },
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
            ) { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                // AirPods taken off: never go on from the TV's speakers.
                guard reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
                MainActor.assumeIsolated { self?.player?.pause() }
            },
        ]
        addCommands()
        trackChanged()
    }

    /// A video or nothing plays: the system controls are not the music's.
    func deactivate() {
        guard active else { return }
        active = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        published = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func interrupted(_ type: AVAudioSession.InterruptionType?, resume: Bool) {
        guard let player else { return }
        switch type {
        case .began:
            resumeAfterInterruption = player.playing
            player.pause()
        case .ended:
            if resumeAfterInterruption, resume { player.resume() }
            resumeAfterInterruption = false
        default:
            break
        }
    }

    // MARK: Now Playing

    func trackChanged() {
        published = nil
        guard active, let url = MusicArtwork.url(player?.current?.artwork), artwork?.url != url else { return update() }
        artwork = nil
        update()
        Task {
            guard let image = await CachedImageLoader.shared.image(url),
                  MusicArtwork.url(player?.current?.artwork) == url
            else { return }
            artwork = (url, Self.artwork(image))
            published = nil
            update()
        }
    }

    /// The system asks for the picture on a queue of its own.
    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Tells the system what changed; a steady position is not news.
    func update() {
        guard active, let player, let track = player.current else { return }
        let position = player.clock.positionMs
        // The time stands still while a track waits for its source (BUG-805).
        let playing = player.playing && !player.buffering
        if let last = published, last.playing == playing, last.track == track.id {
            let passed = last.playing ? Date().timeIntervalSince(last.at) * 1000 : 0
            if abs(Double(last.positionMs) + passed - Double(position)) < 1500 { return }
        }
        published = (position, Date(), playing, track.id)
        var info: [String: Any] = [
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(position) / 1000,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
            MPMediaItemPropertyPlaybackDuration: Double(player.clock.durationMs) / 1000,
            MPMediaItemPropertyTitle: track.title,
        ]
        info[MPMediaItemPropertyArtist] = track.artist
        info[MPMediaItemPropertyAlbumTitle] = track.album
        if let artwork, artwork.url == MusicArtwork.url(track.artwork) {
            info[MPMediaItemPropertyArtwork] = artwork.value
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func addCommands() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ run: @escaping @MainActor (MusicPlayer, Double?) -> Void) {
            command.isEnabled = true
            targets.append((command, command.addTarget { [weak self] event in
                let time = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
                Task { @MainActor in if let player = self?.player { run(player, time) } }
                return .success
            }))
        }
        add(center.playCommand) { player, _ in player.resume() }
        add(center.pauseCommand) { player, _ in player.pause() }
        add(center.togglePlayPauseCommand) { player, _ in player.togglePlayPause() }
        add(center.nextTrackCommand) { player, _ in player.next() }
        add(center.previousTrackCommand) { player, _ in player.previous() }
        add(center.changePlaybackPositionCommand) { player, time in
            if let time { player.seek(toMs: Int64(time * 1000)) }
        }
    }
}
