// SPDX-License-Identifier: MPL-2.0

#if os(iOS)
import Flutter
import UIKit
#elseif os(macOS)
import AppKit
import FlutterMacOS
#endif
import AVFoundation
import AVKit
import AlphaPlayerKit
import Foundation
import PACore

/// One open player: the libmpv engine drawing into a Metal view, the Flutter
/// OSD above it, picture in picture, Now Playing with remote commands and
/// (iOS) the audio session. Main thread.
final class PlayerSession {
    let engine: MPVEngine
    let hub = EngineEventHub()
    let videoView: MPVVideoView
    let controller: PlayerViewController

    private let request: PlayerRequest
    private let nowPlaying: NowPlayingSession
    private let pictureInPicture: PictureInPicture
    private var osdEngine: FlutterEngine?
    private var osdController: FlutterViewController?
    private var bridge: OsdBridge?
    private var observers: [NSObjectProtocol] = []
    private var pipActive = false
    #if os(iOS)
    private let audioSession: PlaybackAudioSession
    private var route: AudioRoute?
    #endif
    private let routePicker = AVRoutePickerView()
    private var onClosed: ((String?) -> Void)?
    private var closed = false

    /// `onClosed` gets the last engine state as JSON once the player is gone.
    init(request: PlayerRequest, osdEntrypoint: String?, onClosed: @escaping (String?) -> Void) throws {
        self.request = request
        self.onClosed = onClosed
        let videoView = MPVVideoView(frame: .zero)
        self.videoView = videoView
        // PLAY-APL-003: no direct `pa-core://` path here. In the Flutter app
        // the loopback proxy runs in the FRB copy of the core, not in the
        // `PACore` copy this plugin links, so no proxy URL can belong to it
        // (ADR "apple-bytesource-bridge"); every URI goes to mpv as it is.
        let engine = try MPVEngine(configuration: MPVEngineConfiguration(
            videoOutput: .metal(videoView.metalLayer),
            byteSources: .disabled
        ))
        self.engine = engine
        let nowPlaying = NowPlayingSession(engine: engine, items: request.nowPlaying)
        self.nowPlaying = nowPlaying
        let pip = PictureInPicture(engine: engine) { nowPlaying.handle($0) }
        pictureInPicture = pip
        #if os(iOS)
        audioSession = PlaybackAudioSession(engine: engine)
        #endif
        controller = PlayerViewController(videoView: videoView, overlayLayer: pip.displayLayer)
        controller.session = self

        engine.setListener(listener: hub)
        hub.add { event, state in
            nowPlaying.update(event: event, state: state)
            pip.update(event: event, state: state)
        }
        pip.onActiveChanged = { [weak self] active in
            guard let self else { return }
            self.pipActive = active
            self.bridge?.notify("pictureInPicture", active)
            #if os(iOS)
            // Back in the app with the video in the PiP window: keep the
            // Metal view idle until the window closes.
            if !active, UIApplication.shared.applicationState == .background {
                self.engine.setVideoSuspended(true)
            }
            #endif
        }
        pip.onRestore = { completion in completion(true) }
        pip.onFailure = { message in NSLog("pa_player_apple: picture in picture: %@", message) }

        if let osdEntrypoint, let osdEngine = OsdEngines.take(entrypoint: osdEntrypoint) {
            self.osdEngine = osdEngine
            bridge = OsdBridge(messenger: osdEngine.binaryMessenger, session: self)
            let osd = FlutterViewController(engine: osdEngine, nibName: nil, bundle: nil)
            #if os(iOS)
            osd.isViewOpaque = false
            osd.view.backgroundColor = .clear
            #elseif os(macOS)
            osd.backgroundColor = .clear
            #endif
            osdController = osd
            controller.attachOverlay(osd)
        }
        observeLifecycle()
    }

    /// Starts loading; the controller is already on screen.
    func start() throws {
        #if os(iOS)
        audioSession.onRouteChange = { [weak self] route in
            self?.route = route
            self?.notifyRoute()
        }
        do {
            try audioSession.activate()
        } catch {
            NSLog("pa_player_apple: audio session: %@", "\(error)")
        }
        #endif
        try engine.openMedia(request: request.open)
    }

    // MARK: OSD commands

    func startPictureInPicture() {
        pictureInPicture.start()
    }

    func stopPictureInPicture() {
        pictureInPicture.stop()
    }

    /// Opens the system AirPlay / output picker. Audio follows the route
    /// (AirPlay speakers, Apple TV); video stays on this device until the
    /// AVPlayer engine (PLAY-APL-002) can hand the stream to the receiver.
    func showRoutePicker() {
        controller.showRoutePicker(routePicker)
    }

    /// Sends what the OSD shows besides the engine state.
    func sendSystemState(to bridge: OsdBridge) {
        bridge.notify("pictureInPicturePossible", PictureInPicture.isSupported)
        bridge.notify("pictureInPicture", pipActive)
        notifyRoute()
    }

    private func notifyRoute() {
        #if os(iOS)
        guard let route else { return }
        bridge?.notify("route", ["name": route.name, "airplay": route.airPlay, "external": route.external])
        #endif
    }

    /// Closes the player: engine, PiP, Now Playing, OSD, controller.
    func close() {
        guard !closed else { return }
        closed = true
        pictureInPicture.stop()
        let finalState = hub.state
        try? engine.closeEngine()
        nowPlaying.close()
        #if os(iOS)
        audioSession.deactivate()
        #endif
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers = []
        bridge?.dispose()
        bridge = nil
        let osdEngine = self.osdEngine
        self.osdEngine = nil
        let osdController = self.osdController
        self.osdController = nil
        let done = onClosed
        onClosed = nil
        controller.dismissPlayer {
            done?(engineStateToJson(state: finalState))
            // After the OSD's own `close` call has been answered.
            DispatchQueue.main.async {
                _ = osdController
                if let osdEngine { OsdEngines.dispose(osdEngine) }
            }
        }
    }

    // MARK: Lifecycle

    private func observeLifecycle() {
        #if os(iOS)
        let center = NotificationCenter.default
        // iOS forbids GPU work in the background: audio goes on, video stops
        // unless it is in the PiP window (drawn on the CPU there).
        observers.append(center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.pipActive else { return }
            self.engine.setVideoSuspended(true)
        })
        observers.append(center.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.engine.setVideoSuspended(false)
        })
        #endif
    }
}
