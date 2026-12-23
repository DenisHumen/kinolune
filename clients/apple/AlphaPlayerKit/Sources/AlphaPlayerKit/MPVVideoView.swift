// SPDX-License-Identifier: MPL-2.0
// Metal surface for `MPVEngineConfiguration.VideoOutput.metal`.

#if canImport(QuartzCore) && (canImport(UIKit) || canImport(AppKit))
import QuartzCore

/// `CAMetalLayer` that ignores the 1×1 drawable size MoltenVK sets to
/// force-complete a presentation (avoids flicker; mpv PR #13651).
public final class MPVMetalLayer: CAMetalLayer {
    override public var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1, Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }

    /// BUG-214: nobody else sets the size. A layer without one makes libmpv
    /// give up on the video and play the sound alone, so an empty view gets
    /// the smallest size the setter takes; libmpv picks a new one up itself.
    func fit(_ size: CGSize, scale: CGFloat) {
        contentsScale = scale
        let pixels = CGSize(width: max(2, (size.width * scale).rounded()),
                            height: max(2, (size.height * scale).rounded()))
        if drawableSize != pixels { drawableSize = pixels }
    }
}

#if canImport(UIKit)
import UIKit

/// A view backed by an `MPVMetalLayer`. Create the engine with
/// `.metal(view.metalLayer)`; the Flutter plugin (PLAY-APL-004) and the tvOS
/// app embed this view.
public final class MPVVideoView: UIView {
    override public class var layerClass: AnyClass { MPVMetalLayer.self }

    public var metalLayer: CAMetalLayer {
        // swiftlint:disable:next force_cast
        layer as! CAMetalLayer
    }

    override public init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = .black
        metalLayer.framebufferOnly = true
        fitLayer()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        fitLayer()
    }

    private func fitLayer() {
        (layer as? MPVMetalLayer)?.fit(bounds.size, scale: UIScreen.main.nativeScale)
    }
}

#elseif canImport(AppKit)
import AppKit

/// A layer-hosting view with an `MPVMetalLayer` (macOS).
public final class MPVVideoView: NSView {
    private let mpvLayer = MPVMetalLayer()
    public var metalLayer: CAMetalLayer { mpvLayer }

    override public init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        metalLayer.framebufferOnly = true
        metalLayer.backgroundColor = NSColor.black.cgColor
        layer = metalLayer
        wantsLayer = true
        fitLayer()
    }

    override public func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitLayer()
    }

    override public func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        fitLayer()
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        fitLayer()
    }

    private func fitLayer() {
        mpvLayer.fit(bounds.size, scale: window?.backingScaleFactor ?? 1)
    }
}
#endif
#endif
