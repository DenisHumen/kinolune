// SPDX-License-Identifier: MPL-2.0
//
// PLAY-DSK-006: what plays in the app, for the system. The lock screen and
// Control Center of iPhone and iPad, the Now Playing menu and the media keys
// of a Mac, headphones and the watch show it and control it. Dart's
// `SystemMediaSession` sends the state and gets the commands over the same
// channel as on Android and Windows.

import AVFoundation
import Foundation
import MediaPlayer

#if os(iOS)
import Flutter
import UIKit
private typealias PlatformImage = UIImage
#else
import AppKit
import FlutterMacOS
private typealias PlatformImage = NSImage
#endif

public final class PaMediaSessionPlugin: NSObject, FlutterPlugin {
    private static let skip: Double = 10

    private let channel: FlutterMethodChannel
    private let center = MPNowPlayingInfoCenter.default()
    private let commands = MPRemoteCommandCenter.shared()
    private var targets: [(MPRemoteCommand, Any)] = []
    private var state: NowPlaying?
    private var artwork: (uri: String, value: MPMediaItemArtwork)?
    private var loading: URLSessionDataTask?
    private var loadingUri: String?

    public static func register(with registrar: FlutterPluginRegistrar) {
        #if os(iOS)
        let messenger = registrar.messenger()
        #else
        let messenger = registrar.messenger
        #endif
        let channel = FlutterMethodChannel(
            name: "app.kinolune/media_session",
            binaryMessenger: messenger
        )
        let plugin = PaMediaSessionPlugin(channel: channel)
        registrar.addMethodCallDelegate(plugin, channel: channel)
        // MUS-011: the sound of the own music engine.
        AudioOutputChannel.register(with: registrar)
    }

    init(channel: FlutterMethodChannel) {
        self.channel = channel
        super.init()
        #if os(iOS)
        let audio = AVAudioSession.sharedInstance()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(interrupted(_:)),
            name: AVAudioSession.interruptionNotification,
            object: audio
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(routeChanged(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: audio
        )
        #endif
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "update":
            if let map = call.arguments as? [String: Any], let next = NowPlaying(map) {
                show(next)
            }
            result(nil)
        case "clear":
            clear()
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    // MARK: Now Playing

    private func show(_ next: NowPlaying) {
        state = next
        if targets.isEmpty { addTargets() }
        enableCommands(next)
        loadArtwork(next.artworkUri)
        publish()
    }

    private func publish() {
        guard let state else { return }
        var info = state.info
        if let artwork, artwork.uri == state.artworkUri {
            info[MPMediaItemPropertyArtwork] = artwork.value
        }
        center.nowPlayingInfo = info
        #if os(macOS)
        // A Mac has no audio session to tell it.
        center.playbackState = state.playing ? .playing : .paused
        #endif
    }

    private func clear() {
        state = nil
        loading?.cancel()
        loading = nil
        loadingUri = nil
        artwork = nil
        for (command, target) in targets { command.removeTarget(target) }
        targets = []
        center.nowPlayingInfo = nil
        #if os(macOS)
        center.playbackState = .stopped
        #endif
    }

    // MARK: Artwork

    private func loadArtwork(_ uri: String?) {
        guard uri != loadingUri else { return }
        loading?.cancel()
        loading = nil
        loadingUri = uri
        guard let uri, artwork?.uri != uri else { return }
        if let url = URL(string: uri), let scheme = url.scheme, scheme.hasPrefix("http") {
            let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                self?.ready(uri, data)
            }
            loading = task
            task.resume()
            return
        }
        let file = uri.hasPrefix("file://") ? URL(string: uri) : URL(fileURLWithPath: uri)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.ready(uri, file.flatMap { try? Data(contentsOf: $0) })
        }
    }

    private func ready(_ uri: String, _ data: Data?) {
        guard let data, let image = PlatformImage(data: data) else { return }
        let value = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        DispatchQueue.main.async {
            guard self.loadingUri == uri, self.state?.artworkUri == uri else { return }
            self.artwork = (uri, value)
            self.publish()
        }
    }

    // MARK: Commands

    private func addTargets() {
        add(commands.playCommand) { _ in ("play", nil) }
        add(commands.pauseCommand) { _ in ("pause", nil) }
        add(commands.togglePlayPauseCommand) { state in (state.playing ? "pause" : "play", nil) }
        add(commands.nextTrackCommand) { _ in ("next", nil) }
        add(commands.previousTrackCommand) { _ in ("previous", nil) }
        add(commands.stopCommand) { _ in ("stop", nil) }
        commands.skipForwardCommand.preferredIntervals = [NSNumber(value: Self.skip)]
        commands.skipBackwardCommand.preferredIntervals = [NSNumber(value: Self.skip)]
        add(commands.skipForwardCommand) { ("seek", $0.position(after: Self.skip)) }
        add(commands.skipBackwardCommand) { ("seek", $0.position(after: -Self.skip)) }
        let seek = commands.changePlaybackPositionCommand
        let target = seek.addTarget { [weak self] event in
            guard let self, self.state != nil,
                  let event = event as? MPChangePlaybackPositionCommandEvent
            else { return .noActionableNowPlayingItem }
            self.send("seek", event.positionTime)
            return .success
        }
        targets.append((seek, target))
    }

    private func add(
        _ command: MPRemoteCommand,
        _ action: @escaping (NowPlaying) -> (String, Double?)
    ) {
        let target = command.addTarget { [weak self] _ in
            guard let self, let state = self.state else { return .noActionableNowPlayingItem }
            let (name, position) = action(state)
            self.send(name, position)
            return .success
        }
        targets.append((command, target))
    }

    private func enableCommands(_ state: NowPlaying) {
        let tracks = state.hasNext || state.hasPrevious
        commands.nextTrackCommand.isEnabled = state.hasNext
        commands.previousTrackCommand.isEnabled = state.hasPrevious
        // The lock screen has room for one pair: tracks when there are any.
        commands.skipForwardCommand.isEnabled = state.seekable && !tracks
        commands.skipBackwardCommand.isEnabled = state.seekable && !tracks
        commands.changePlaybackPositionCommand.isEnabled = state.seekable
    }

    private func send(_ action: String, _ position: Double? = nil) {
        var arguments: [String: Any] = ["action": action]
        if let position { arguments["positionMs"] = Int(position * 1000) }
        DispatchQueue.main.async {
            self.channel.invokeMethod("command", arguments: arguments)
        }
    }

    // MARK: Calls and headphones

    #if os(iOS)
    /// Whether a call, not the person, stopped the playback.
    private var pausedByCall = false

    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw)
        else { return }
        let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
            .map(AVAudioSession.InterruptionOptions.init(rawValue:)) ?? []
        DispatchQueue.main.async {
            switch type {
            case .began:
                guard self.state?.playing == true else { return }
                self.pausedByCall = true
                self.send("pause")
            case .ended:
                let resume = self.pausedByCall && options.contains(.shouldResume)
                self.pausedByCall = false
                if resume { self.send("play") }
            @unknown default:
                break
            }
        }
    }

    /// Headphones unplugged: the film does not go on aloud.
    @objc private func routeChanged(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
        else { return }
        DispatchQueue.main.async {
            if self.state?.playing == true { self.send("pause") }
        }
    }
    #endif
}

/// The state Dart sent (`MediaSessionInfo.toMap`).
struct NowPlaying {
    let kind: String
    let title: String
    let subtitle: String?
    let album: String?
    let artworkUri: String?
    let duration: Double
    let position: Double
    let playing: Bool
    let moving: Bool
    let rate: Double
    let hasNext: Bool
    let hasPrevious: Bool
    let seekable: Bool
    private let at = Date()

    init?(_ map: [String: Any]) {
        guard let title = map["title"] as? String else { return nil }
        func seconds(_ key: String) -> Double { Double(map[key] as? Int ?? 0) / 1000 }
        func flag(_ key: String) -> Bool { map[key] as? Bool ?? false }
        func text(_ key: String) -> String? {
            (map[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        self.title = title
        kind = map["kind"] as? String ?? "video"
        subtitle = text("subtitle")
        album = text("album")
        artworkUri = text("artworkUri")
        duration = seconds("durationMs")
        position = seconds("positionMs")
        playing = flag("playing") && !flag("ended")
        moving = playing && !flag("buffering")
        rate = map["rate"] as? Double ?? 1
        hasNext = flag("hasNext")
        hasPrevious = flag("hasPrevious")
        seekable = flag("seekable")
    }

    /// Where playback is now plus `seconds`, inside the film.
    func position(after seconds: Double) -> Double {
        let now = position + (moving ? Date().timeIntervalSince(at) * rate : 0)
        return max(0, min(now + seconds, duration > 0 ? duration : .infinity))
    }

    var info: [String: Any] {
        let media: MPNowPlayingInfoMediaType = kind == "music" ? .audio : .video
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyMediaType: media.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            // 0 while it does not move: the system counts on from here.
            MPNowPlayingInfoPropertyPlaybackRate: moving ? rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let subtitle { info[MPMediaItemPropertyArtist] = subtitle }
        if let album { info[MPMediaItemPropertyAlbumTitle] = album }
        if kind == "live" {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
        } else if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        return info
    }
}
