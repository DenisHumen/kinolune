// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: what the player shows of one engine.

import AVFoundation
import AlphaPlayerKit
import PACore
#if os(iOS)
import UIKit

typealias PlatformView = UIView
#elseif os(macOS)
import AppKit

typealias PlatformView = NSView
#endif

/// An engine with its video view and picture in picture. Main thread.
final class PlayerSurface {
    let engine: PlayerEngine
    let view: PlatformView
    let pictureInPicture: PictureInPicture
    /// Where mpv draws while picture in picture runs, above the view; our
    /// own engine needs none.
    let overlayLayer: CALayer?
    /// No video in the background: the system gives neither the GPU nor its
    /// decoder there.
    let setVideoSuspended: (Bool) -> Void

    private init(
        engine: PlayerEngine, view: PlatformView, pictureInPicture: PictureInPicture,
        overlayLayer: CALayer?, setVideoSuspended: @escaping (Bool) -> Void
    ) {
        self.engine = engine
        self.view = view
        self.pictureInPicture = pictureInPicture
        self.overlayLayer = overlayLayer
        self.setVideoSuspended = setVideoSuspended
    }

    /// libmpv, drawing into a Metal view.
    static func mpv(commands: @escaping (RemoteCommand) -> Void) throws -> PlayerSurface {
        let view = MPVVideoView(frame: .zero)
        // PLAY-APL-003: no direct `pa-core://` path here. In the Flutter app
        // the loopback proxy runs in the FRB copy of the core, not in the
        // `PACore` copy this plugin links, so no proxy URL can belong to it
        // (ADR "apple-bytesource-bridge"); every URI goes to mpv as it is.
        let engine = try MPVEngine(configuration: MPVEngineConfiguration(
            videoOutput: .metal(view.metalLayer),
            byteSources: .disabled
        ))
        let pip = PictureInPicture(engine: engine, commands: commands)
        return PlayerSurface(engine: engine, view: view, pictureInPicture: pip,
                             overlayLayer: pip.displayLayer, setVideoSuspended: engine.setVideoSuspended)
    }

    /// Our own engine: HDR and Dolby Vision as the system shows them.
    static func own(commands: @escaping (RemoteCommand) -> Void) -> PlayerSurface {
        let engine = SampleBufferEngine(configuration: SampleBufferEngineConfiguration(resolver: .disabled))
        let view = SampleBufferVideoView(engine: engine)
        view.showTextSubtitles()
        return PlayerSurface(engine: engine, view: view,
                             pictureInPicture: PictureInPicture(engine: engine, commands: commands),
                             overlayLayer: nil, setVideoSuspended: engine.setVideoSuspended)
    }
}
