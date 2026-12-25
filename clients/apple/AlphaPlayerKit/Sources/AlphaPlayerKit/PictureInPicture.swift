// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-004: picture in picture for the mpv engine and our own through
// AVPictureInPictureController with an AVSampleBufferDisplayLayer content
// source (iOS 15+, iPadOS, macOS 12+, tvOS 15+).

#if canImport(AVKit) && canImport(MediaPlayer)
import AVFoundation
import AVKit
import CoreMedia
import Foundation
import PACore
import QuartzCore

/// Picture in picture for an `MPVEngine` or a `SampleBufferEngine`.
///
/// Our own engine already draws into a layer the system can take: its video
/// view is all the app adds. Drawn subtitles (ASS, PGS, VobSub) stay in the app.
///
/// For mpv, add `displayLayer` above the engine's video view, sized like it. On
/// `start()` the video moves to that layer (`MPVSampleBufferRenderer`),
/// the layer is shown and, as soon as the system allows it, the PiP window
/// opens. When it closes, the video goes back to the Metal view. PiP
/// controls (play, pause, skip) act on the engine through the same rules as
/// the lock screen (`NowPlayingSession.handle`).
///
/// Main thread only, except `update`, which the engine's hub may call on
/// any thread.
public final class PictureInPicture: NSObject, @unchecked Sendable {
    /// Whether this device can show picture in picture at all.
    public static var isSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }

    /// mpv only: draws the video into `displayLayer` while PiP runs.
    public let renderer: MPVSampleBufferRenderer?
    public let displayLayer: AVSampleBufferDisplayLayer

    /// PiP window opened (`true`) or closed (`false`).
    public var onActiveChanged: ((Bool) -> Void)?
    /// The user tapped "back to the app" in the PiP window: show the player
    /// again, then call the completion with `true`.
    public var onRestore: ((@escaping (Bool) -> Void) -> Void)?
    /// The PiP window is about to open: an app that pauses in the background
    /// must know before it gets there.
    public var onWillStart: (() -> Void)?
    /// Could not start (reason for logs).
    public var onFailure: ((String) -> Void)?

    private let commands: (RemoteCommand) -> Void
    private var controller: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var timebase: CMTimebase?
    private var state = engineStateDefault()
    private var startRequested = false

    /// `commands` runs play, pause and skip from the PiP window (usually
    /// `NowPlayingSession.handle`).
    public convenience init(engine: MPVEngine, commands: @escaping (RemoteCommand) -> Void) {
        let renderer = MPVSampleBufferRenderer(engine: engine)
        self.init(renderer: renderer, layer: renderer.displayLayer, commands: commands)
        var timebase: CMTimebase?
        CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &timebase)
        if let timebase {
            CMTimebaseSetRate(timebase, rate: 0)
            renderer.displayLayer.controlTimebase = timebase
        }
        self.timebase = timebase
        renderer.displayLayer.isHidden = true
    }

    /// The clock of the layer stays that of the engine.
    public convenience init(engine: SampleBufferEngine, commands: @escaping (RemoteCommand) -> Void) {
        self.init(renderer: nil, layer: engine.displayLayer, commands: commands)
    }

    private init(renderer: MPVSampleBufferRenderer?, layer: AVSampleBufferDisplayLayer, commands: @escaping (RemoteCommand) -> Void) {
        self.renderer = renderer
        displayLayer = layer
        self.commands = commands
        super.init()
        guard Self.isSupported else { return }
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: layer,
            playbackDelegate: self
        )
        let controller = AVPictureInPictureController(contentSource: source)
        controller.delegate = self
        #if os(iOS)
        // The video is drawn into the PiP layer only on request.
        controller.canStartPictureInPictureAutomaticallyFromInline = false
        #endif
        self.controller = controller
        possibleObservation = controller.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] controller, _ in
            onMain { self?.startIfPossible(controller) }
        }
    }

    #if os(iOS)
    /// Leaving the app opens the PiP window by itself. Our own engine only:
    /// mpv draws into the layer on request.
    public var startsAutomatically: Bool {
        get { controller?.canStartPictureInPictureAutomaticallyFromInline ?? false }
        set { if renderer == nil { controller?.canStartPictureInPictureAutomaticallyFromInline = newValue } }
    }
    #endif

    public var isActive: Bool {
        controller?.isPictureInPictureActive ?? false
    }

    /// Opens the PiP window. Main thread.
    public func start() {
        guard let controller else {
            onFailure?("picture in picture is not supported on this device")
            return
        }
        guard !controller.isPictureInPictureActive else { return }
        do {
            try renderer?.start()
        } catch {
            onFailure?("\(error)")
            return
        }
        displayLayer.isHidden = false
        startRequested = true
        startIfPossible(controller)
    }

    /// Closes the PiP window; the video returns to the Metal view.
    public func stop() {
        startRequested = false
        if let controller, controller.isPictureInPictureActive {
            controller.stopPictureInPicture()
        } else {
            finish()
        }
    }

    /// Hub observer: keeps the PiP progress bar and play button in step.
    public func update(event: EngineEvent, state: EngineState) {
        onMain {
            self.state = state
            if let timebase = self.timebase {
                CMTimebaseSetTime(timebase, time: CMTime(value: CMTimeValue(state.positionMs), timescale: 1000))
                CMTimebaseSetRate(timebase, rate: state.playing && !state.buffering ? state.rate : 0)
            }
            switch event {
            case .playingChanged, .loaded, .loading, .ended:
                self.controller?.invalidatePlaybackState()
            case .closed:
                self.stop()
            default:
                break
            }
        }
    }

    private func startIfPossible(_ controller: AVPictureInPictureController) {
        guard startRequested, controller.isPictureInPicturePossible, !controller.isPictureInPictureActive else { return }
        startRequested = false
        controller.startPictureInPicture()
    }

    private func finish() {
        // Our own engine goes on in the same layer.
        guard let renderer else { return }
        renderer.stop()
        displayLayer.isHidden = true
        if #available(iOS 17.0, tvOS 17.0, macOS 14.0, *) {
            displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        } else {
            displayLayer.flushAndRemoveImage()
        }
    }
}

extension PictureInPicture: AVPictureInPictureControllerDelegate {
    public func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onWillStart?()
    }

    public func pictureInPictureControllerDidStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        onActiveChanged?(true)
    }

    public func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
        finish()
        onActiveChanged?(false)
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        failedToStartPictureInPictureWithError error: Error
    ) {
        finish()
        onFailure?(error.localizedDescription)
        onActiveChanged?(false)
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        if let onRestore {
            onRestore(completionHandler)
        } else {
            completionHandler(true)
        }
    }
}

extension PictureInPicture: AVPictureInPictureSampleBufferPlaybackDelegate {
    public func pictureInPictureController(_ pictureInPictureController: AVPictureInPictureController, setPlaying playing: Bool) {
        commands(playing ? .play : .pause)
    }

    public func pictureInPictureControllerTimeRangeForPlayback(_ pictureInPictureController: AVPictureInPictureController) -> CMTimeRange {
        guard state.durationMs > 0 else {
            // Live: no progress bar.
            return CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
        }
        return CMTimeRange(start: .zero, duration: CMTime(value: CMTimeValue(state.durationMs), timescale: 1000))
    }

    public func pictureInPictureControllerIsPlaybackPaused(_ pictureInPictureController: AVPictureInPictureController) -> Bool {
        !state.playing
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        didTransitionToRenderSize newRenderSize: CMVideoDimensions
    ) {
        guard newRenderSize.width > 0, newRenderSize.height > 0 else { return }
        renderer?.renderBox = CGSize(width: Int(newRenderSize.width), height: Int(newRenderSize.height))
    }

    public func pictureInPictureController(
        _ pictureInPictureController: AVPictureInPictureController,
        skipByInterval skipInterval: CMTime,
        completion completionHandler: @escaping () -> Void
    ) {
        commands(.skip(seconds: skipInterval.seconds))
        completionHandler()
    }
}
#endif
