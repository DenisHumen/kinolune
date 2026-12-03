// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-002: video surface of `AVPlayerEngine` — an `AVPlayerLayer`,
// which shows HDR10, HLG and Dolby Vision natively, and on Apple TV asks
// the display for the dynamic range and frame rate of the item (Match
// Content).

#if canImport(AVFoundation) && (canImport(UIKit) || canImport(AppKit))
import AVFoundation

#if canImport(UIKit)
import UIKit
#if os(tvOS)
import AVKit
#endif

/// A view backed by an `AVPlayerLayer` that shows an `AVPlayerEngine`.
/// Picture in picture: `AVPictureInPictureController(playerLayer:)`.
public final class AVPlayerVideoView: UIView {
    override public class var layerClass: AnyClass { AVPlayerLayer.self }

    public var playerLayer: AVPlayerLayer {
        // swiftlint:disable:next force_cast
        layer as! AVPlayerLayer
    }

    #if os(tvOS)
    /// Match Content (dynamic range and frame rate of the display). On by
    /// default; the system applies it only if the user turned it on in
    /// Settings → Video and Audio.
    public var matchesContent = true {
        didSet { updateDisplayCriteria() }
    }
    #endif

    public init(engine: AVPlayerEngine) {
        super.init(frame: .zero)
        setUp()
        playerLayer.player = engine.player
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    /// Shows `engine`, or nothing.
    public func attach(_ engine: AVPlayerEngine?) {
        playerLayer.player = engine?.player
        #if os(tvOS)
        updateDisplayCriteria()
        #endif
    }

    private func setUp() {
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    #if os(tvOS)
    override public func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayCriteria()
    }

    override public func willMove(toWindow newWindow: UIWindow?) {
        // Leaving the screen: give the display back to the system mode.
        if newWindow == nil {
            window?.avDisplayManager.preferredDisplayCriteria = nil
        }
        super.willMove(toWindow: newWindow)
    }

    /// Asks the display for the mode of the current item. Main thread; call
    /// it when the engine sends `Loaded` (a new item, e.g. through
    /// `EngineEventHub`). Also runs when the view enters a window.
    public func updateDisplayCriteria() {
        guard let manager = window?.avDisplayManager else { return }
        guard matchesContent, let asset = playerLayer.player?.currentItem?.asset
        else {
            manager.preferredDisplayCriteria = nil
            return
        }
        manager.preferredDisplayCriteria = asset.preferredDisplayCriteria
    }
    #endif
}

#elseif canImport(AppKit)
import AppKit

/// A layer-hosting view with an `AVPlayerLayer` that shows an
/// `AVPlayerEngine` (macOS; HDR on EDR displays).
public final class AVPlayerVideoView: NSView {
    public let playerLayer = AVPlayerLayer()

    public init(engine: AVPlayerEngine) {
        super.init(frame: .zero)
        setUp()
        playerLayer.player = engine.player
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    /// Shows `engine`, or nothing.
    public func attach(_ engine: AVPlayerEngine?) {
        playerLayer.player = engine?.player
    }

    private func setUp() {
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer = playerLayer
        wantsLayer = true
    }
}
#endif
#endif
