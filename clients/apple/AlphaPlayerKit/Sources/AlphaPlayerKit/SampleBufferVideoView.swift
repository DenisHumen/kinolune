// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005, 009: video surface of `SampleBufferEngine`; on Apple TV it
// asks the display for the frame rate and dynamic range of the film (Match
// Content) and waits for the switch before the film starts.

#if canImport(AVFoundation) && (canImport(UIKit) || canImport(AppKit))
import AVFoundation

#if canImport(UIKit)
import UIKit
#if os(tvOS)
import AVKit
#endif

/// A view that shows a `SampleBufferEngine`.
public final class SampleBufferVideoView: UIView {
    private weak var engine: SampleBufferEngine?
    private var textLayer: TextSubtitleLayer?

    #if os(tvOS)
    /// Match Content. On by default; the system applies it only if the user
    /// turned it on in Settings → Video and Audio.
    public var matchesContent = true {
        didSet { updateDisplayCriteria() }
    }
    #endif

    public init(engine: SampleBufferEngine) {
        super.init(frame: .zero)
        backgroundColor = .black
        attach(engine)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
    }

    /// Shows `engine`, or nothing.
    public func attach(_ engine: SampleBufferEngine?) {
        self.engine?.onVideoChanged(nil)
        self.engine?.displayLayer.removeFromSuperlayer()
        self.engine?.subtitles.layer.removeFromSuperlayer()
        self.engine = engine
        if let engine {
            layer.addSublayer(engine.displayLayer)
            layer.addSublayer(engine.subtitles.layer)
            #if os(tvOS)
            engine.onVideoChanged { [weak self] in
                DispatchQueue.main.async { self?.updateDisplayCriteria() }
            }
            #endif
        }
        setNeedsLayout()
        #if os(tvOS)
        updateDisplayCriteria()
        #endif
    }

    /// Shows text subtitles over the picture, for an app without its own
    /// label. ASS, PGS and VobSub are always drawn.
    public func showTextSubtitles() {
        guard textLayer == nil else { return }
        let text = TextSubtitleLayer()
        textLayer = text
        engine?.setSubtitleTextHandler { [weak text] string in
            DispatchQueue.main.async { text?.show(string) }
        }
        layer.addSublayer(text)
        setNeedsLayout()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        engine?.displayLayer.frame = bounds
        CATransaction.commit()
        engine?.subtitles.layOut(in: bounds, scale: traitCollection.displayScale, bottomUp: false)
        textLayer?.layOut(in: bounds, scale: traitCollection.displayScale, bottomUp: false)
    }

    #if os(tvOS)
    override public func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayCriteria()
    }

    override public func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            window?.avDisplayManager.preferredDisplayCriteria = nil
        }
        super.willMove(toWindow: newWindow)
    }

    /// Asks the display for the mode of the current film. Main thread.
    public func updateDisplayCriteria() {
        guard let manager = window?.avDisplayManager else { return }
        guard matchesContent, #available(tvOS 17.0, *), let source = engine?.displayCriteriaSource else {
            manager.preferredDisplayCriteria = nil
            return
        }
        manager.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(source.fps), formatDescription: source.format)
    }
    #endif
}

#elseif canImport(AppKit)
import AppKit

/// A layer-hosting view that shows a `SampleBufferEngine` (macOS; HDR on EDR
/// displays).
public final class SampleBufferVideoView: NSView {
    private weak var engine: SampleBufferEngine?
    private var textLayer: TextSubtitleLayer?

    public init(engine: SampleBufferEngine) {
        super.init(frame: .zero)
        setUp()
        attach(engine)
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    /// Shows `engine`, or nothing.
    public func attach(_ engine: SampleBufferEngine?) {
        self.engine?.displayLayer.removeFromSuperlayer()
        self.engine?.subtitles.layer.removeFromSuperlayer()
        self.engine = engine
        if let engine {
            layer?.addSublayer(engine.displayLayer)
            layer?.addSublayer(engine.subtitles.layer)
        }
        needsLayout = true
    }

    /// Shows text subtitles over the picture, for an app without its own
    /// label. ASS, PGS and VobSub are always drawn.
    public func showTextSubtitles() {
        guard textLayer == nil else { return }
        let text = TextSubtitleLayer()
        textLayer = text
        engine?.setSubtitleTextHandler { [weak text] string in
            DispatchQueue.main.async { text?.show(string) }
        }
        layer?.addSublayer(text)
        needsLayout = true
    }

    override public func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        engine?.displayLayer.frame = bounds
        CATransaction.commit()
        engine?.subtitles.layOut(in: bounds, scale: window?.backingScaleFactor ?? 2, bottomUp: true)
        textLayer?.layOut(in: bounds, scale: window?.backingScaleFactor ?? 2, bottomUp: true)
    }

    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsLayout = true
    }

    private func setUp() {
        let host = CALayer()
        host.backgroundColor = CGColor(gray: 0, alpha: 1)
        layer = host
        wantsLayer = true
    }
}
#endif
#endif
