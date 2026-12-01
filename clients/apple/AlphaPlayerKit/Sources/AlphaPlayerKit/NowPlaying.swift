// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: Now Playing (lock screen, Control Center, the Mac menu bar,
// Apple Watch "Now Playing") and remote commands (headphone buttons, media
// keys, CarPlay, the lock screen) for any `PlayerEngine`.

#if canImport(MediaPlayer)
import Foundation
import MediaPlayer
import PACore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// What the system shows for a playlist item besides the engine state.
public struct NowPlayingItem: Equatable {
    public var title: String?
    /// Second line: the show and episode, the album or the channel.
    public var subtitle: String?
    /// Local image file (poster, still).
    public var artworkPath: String?

    public init(title: String? = nil, subtitle: String? = nil, artworkPath: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.artworkPath = artworkPath
    }
}

/// `MPNowPlayingInfoCenter` keys for an engine state. Pure, for tests.
public enum NowPlayingInfo {
    public static func make(state: EngineState, item: NowPlayingItem?, queueCount: Int) -> [String: Any] {
        var info: [String: Any] = [
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(state.positionMs) / 1000,
            // 0 while paused or buffering: the system extrapolates the
            // elapsed time with this rate.
            MPNowPlayingInfoPropertyPlaybackRate: state.playing && !state.buffering ? state.rate : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackQueueIndex: Int(state.playlistIndex),
            MPNowPlayingInfoPropertyPlaybackQueueCount: max(queueCount, 1),
        ]
        if state.durationMs > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(state.durationMs) / 1000
            info[MPNowPlayingInfoPropertyPlaybackProgress] = min(Double(state.positionMs) / Double(state.durationMs), 1)
        } else if state.loaded {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        }
        if let title = item?.title, !title.isEmpty {
            info[MPMediaItemPropertyTitle] = title
        }
        if let subtitle = item?.subtitle, !subtitle.isEmpty {
            info[MPMediaItemPropertyArtist] = subtitle
        }
        return info
    }
}

/// A command from the system media controls, mapped to the engine.
public enum RemoteCommand: Equatable {
    case play
    case pause
    case togglePlayPause
    case seek(toMs: UInt64)
    case skip(seconds: Double)
    case next
    case previous
    case rate(Double)
}

/// Publishes the engine state to `MPNowPlayingInfoCenter` and sends
/// `MPRemoteCommandCenter` commands to the engine while a player is open.
///
/// Attach it to the engine's `EngineEventHub`; call `close()` when the
/// player closes, which clears Now Playing and removes the command targets.
public final class NowPlayingSession: @unchecked Sendable {
    /// Seconds for the skip buttons (lock screen, headphones, PiP).
    public static let skipInterval: Double = 10
    public static let rates: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 2]

    private let engine: PlayerEngine
    private let items: [NowPlayingItem]
    private let center: MPNowPlayingInfoCenter
    private let commands: MPRemoteCommandCenter
    private var targets: [(MPRemoteCommand, Any)] = []
    private var artwork: (path: String, value: MPMediaItemArtwork)?
    private var lastPublished: (positionMs: UInt64, at: Date, rate: Double)?
    private var closed = false

    public init(
        engine: PlayerEngine,
        items: [NowPlayingItem],
        center: MPNowPlayingInfoCenter = .default(),
        commands: MPRemoteCommandCenter = .shared()
    ) {
        self.engine = engine
        self.items = items
        self.center = center
        self.commands = commands
        onMain { self.addTargets() }
    }

    /// Hub observer: publishes on every event except steady position ticks
    /// (the system extrapolates those from the rate).
    public func update(event: EngineEvent, state: EngineState) {
        onMain {
            guard !self.closed else { return }
            if case .closed = event {
                self.close()
                return
            }
            if case .position = event, !self.jumped(state) { return }
            self.publish(state)
        }
    }

    /// Clears Now Playing and removes the command targets. Main thread or not.
    public func close() {
        onMain {
            guard !self.closed else { return }
            self.closed = true
            for (command, target) in self.targets {
                command.removeTarget(target)
            }
            self.targets = []
            self.center.nowPlayingInfo = nil
            #if os(macOS)
            self.center.playbackState = .stopped
            #endif
        }
    }

    /// Runs a remote command on the engine. Public for tests and for the
    /// picture in picture controls, which use the same rules.
    @discardableResult
    public func handle(_ command: RemoteCommand) -> MPRemoteCommandHandlerStatus {
        let state = engine.state()
        guard state.loaded || command == .play || command == .togglePlayPause else {
            return .noActionableNowPlayingItem
        }
        do {
            switch command {
            case .play:
                try engine.play()
            case .pause:
                try engine.pause()
            case .togglePlayPause:
                try state.playing ? engine.pause() : engine.play()
            case let .seek(toMs):
                try engine.seek(positionMs: state.durationMs > 0 ? min(toMs, state.durationMs) : toMs)
            case let .skip(seconds):
                let target = Int64(state.positionMs) + Int64(seconds * 1000)
                let clamped = state.durationMs > 0 ? min(max(target, 0), Int64(state.durationMs)) : max(target, 0)
                try engine.seek(positionMs: UInt64(clamped))
            case .next:
                let next = state.playlistIndex + 1
                guard Int(next) < items.count else { return .noSuchContent }
                try engine.jump(index: next)
            case .previous:
                // Like every player: back to the start first, then the previous item.
                if state.positionMs > 3000 || state.playlistIndex == 0 {
                    try engine.seek(positionMs: 0)
                } else {
                    try engine.jump(index: state.playlistIndex - 1)
                }
            case let .rate(rate):
                try engine.setRate(rate: rate)
            }
            return .success
        } catch {
            return .commandFailed
        }
    }

    // MARK: - Main thread

    private func jumped(_ state: EngineState) -> Bool {
        guard let last = lastPublished else { return true }
        let expected = Double(last.positionMs) + Date().timeIntervalSince(last.at) * 1000 * last.rate
        return abs(expected - Double(state.positionMs)) > 1500
    }

    private func publish(_ state: EngineState) {
        let index = Int(state.playlistIndex)
        let item = index < items.count ? items[index] : nil
        var info = NowPlayingInfo.make(state: state, item: item, queueCount: items.count)
        if let artwork = artwork(for: item?.artworkPath) {
            info[MPMediaItemPropertyArtwork] = artwork
        }
        center.nowPlayingInfo = info
        #if os(macOS)
        center.playbackState = state.playing ? .playing : .paused
        #endif
        let rate = info[MPNowPlayingInfoPropertyPlaybackRate] as? Double ?? 0
        lastPublished = (state.positionMs, Date(), rate)
        commands.nextTrackCommand.isEnabled = index + 1 < items.count
        commands.previousTrackCommand.isEnabled = items.count > 1
        commands.changePlaybackPositionCommand.isEnabled = state.durationMs > 0
    }

    private func artwork(for path: String?) -> MPMediaItemArtwork? {
        guard let path, !path.isEmpty else { return nil }
        if let artwork, artwork.path == path { return artwork.value }
        #if canImport(UIKit)
        guard let image = UIImage(contentsOfFile: path) else { return nil }
        #else
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        #endif
        let value = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        artwork = (path, value)
        return value
    }

    private func addTargets() {
        func add(_ command: MPRemoteCommand, _ map: @escaping (MPRemoteCommandEvent) -> RemoteCommand?) {
            command.isEnabled = true
            let target = command.addTarget { [weak self] event in
                guard let self, let mapped = map(event) else { return .commandFailed }
                return self.handle(mapped)
            }
            targets.append((command, target))
        }
        add(commands.playCommand) { _ in .play }
        add(commands.pauseCommand) { _ in .pause }
        add(commands.togglePlayPauseCommand) { _ in .togglePlayPause }
        add(commands.changePlaybackPositionCommand) { event in
            (event as? MPChangePlaybackPositionCommandEvent).map { RemoteCommand.seek(toMs: UInt64(max($0.positionTime, 0) * 1000)) }
        }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skipInterval)]
        add(commands.skipForwardCommand) { event in
            RemoteCommand.skip(seconds: (event as? MPSkipIntervalCommandEvent)?.interval ?? Self.skipInterval)
        }
        add(commands.skipBackwardCommand) { event in
            RemoteCommand.skip(seconds: -((event as? MPSkipIntervalCommandEvent)?.interval ?? Self.skipInterval))
        }
        add(commands.nextTrackCommand) { _ in .next }
        add(commands.previousTrackCommand) { _ in .previous }
        commands.changePlaybackRateCommand.supportedPlaybackRates = Self.rates.map { NSNumber(value: $0) }
        add(commands.changePlaybackRateCommand) { event in
            (event as? MPChangePlaybackRateCommandEvent).map { RemoteCommand.rate(Double($0.playbackRate)) }
        }
        commands.nextTrackCommand.isEnabled = items.count > 1
        commands.previousTrackCommand.isEnabled = items.count > 1
    }
}

func onMain(_ body: @escaping () -> Void) {
    if Thread.isMainThread {
        body()
    } else {
        DispatchQueue.main.async(execute: body)
    }
}
#endif
