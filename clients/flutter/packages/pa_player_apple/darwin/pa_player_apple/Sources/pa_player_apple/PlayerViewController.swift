// SPDX-License-Identifier: MPL-2.0

import AVFoundation
import AVKit
import AlphaPlayerKit
import QuartzCore

#if os(iOS)
import Flutter
import UIKit

/// The player screen on iPhone and iPad: presented full screen over the
/// Flutter app (ADR-0003). From the back: the video view of the engine, the
/// picture in picture layer of mpv (shown only while PiP runs) and the transparent
/// Flutter OSD.
final class PlayerViewController: UIViewController {
    weak var session: PlayerSession?
    private var videoView: PlatformView
    private var overlayLayer: CALayer?
    private var overlay: UIViewController?

    init(videoView: PlatformView, overlayLayer: CALayer?) {
        self.videoView = videoView
        self.overlayLayer = overlayLayer
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        modalTransitionStyle = .crossDissolve
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .black
        installVideo(in: root)
        view = root
        if let overlay { install(overlay) }
    }

    /// Another engine took over.
    func show(videoView: PlatformView, overlayLayer: CALayer?) {
        self.videoView.removeFromSuperview()
        self.overlayLayer?.removeFromSuperlayer()
        self.videoView = videoView
        self.overlayLayer = overlayLayer
        if isViewLoaded { installVideo(in: view) }
    }

    /// At the back, under the OSD.
    private func installVideo(in root: UIView) {
        videoView.frame = root.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.insertSubview(videoView, at: 0)
        guard let overlayLayer else { return }
        overlayLayer.frame = root.bounds
        root.layer.insertSublayer(overlayLayer, above: videoView.layer)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayLayer?.frame = view.bounds
        CATransaction.commit()
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var prefersStatusBarHidden: Bool { true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .allButUpsideDown }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// The OSD above the video.
    func attachOverlay(_ controller: UIViewController) {
        overlay = controller
        if isViewLoaded { install(controller) }
    }

    private func install(_ controller: UIViewController) {
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        controller.view.backgroundColor = .clear
        view.addSubview(controller.view)
        controller.didMove(toParent: self)
    }

    func present(from host: UIViewController) {
        host.present(self, animated: true)
    }

    func dismissPlayer(_ completion: @escaping () -> Void) {
        let finish = { [weak self] in
            if let overlay = self?.overlay {
                overlay.willMove(toParent: nil)
                overlay.view.removeFromSuperview()
                overlay.removeFromParent()
            }
            self?.overlay = nil
            completion()
        }
        if presentingViewController != nil {
            dismiss(animated: true, completion: finish)
        } else {
            finish()
        }
    }

    /// AVRoutePickerView has no API to open its menu: it is put off screen
    /// and its button is tapped.
    func showRoutePicker(_ picker: AVRoutePickerView) {
        if picker.superview == nil {
            picker.frame = CGRect(x: -100, y: -100, width: 44, height: 44)
            picker.prioritizesVideoDevices = true
            view.addSubview(picker)
        }
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .touchUpInside)
        }
    }
}

#elseif os(macOS)
import AppKit
import FlutterMacOS

/// The player on the Mac: a view controller over the whole content of the
/// app window (the Flutter app stays underneath), from the back the video
/// view of the engine, the PiP layer of mpv and the transparent Flutter OSD.
final class PlayerViewController: NSViewController {
    weak var session: PlayerSession?
    private var videoView: PlatformView
    private var overlayLayer: CALayer?
    private var overlay: NSViewController?

    init(videoView: PlatformView, overlayLayer: CALayer?) {
        self.videoView = videoView
        self.overlayLayer = overlayLayer
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("not used")
    }

    override func loadView() {
        let root = NSView()
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.black.cgColor
        installVideo(in: root)
        view = root
        if let overlay { install(overlay) }
    }

    /// Another engine took over.
    func show(videoView: PlatformView, overlayLayer: CALayer?) {
        self.videoView.removeFromSuperview()
        self.overlayLayer?.removeFromSuperlayer()
        self.videoView = videoView
        self.overlayLayer = overlayLayer
        if isViewLoaded { installVideo(in: view) }
    }

    /// At the back, under the OSD.
    private func installVideo(in root: NSView) {
        videoView.frame = root.bounds
        videoView.autoresizingMask = [.width, .height]
        root.addSubview(videoView, positioned: .below, relativeTo: nil)
        guard let overlayLayer else { return }
        overlayLayer.frame = root.bounds
        overlayLayer.zPosition = 1
        root.layer?.addSublayer(overlayLayer)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlayLayer?.frame = view.bounds
        CATransaction.commit()
    }

    func attachOverlay(_ controller: NSViewController) {
        overlay = controller
        if isViewLoaded { install(controller) }
    }

    private func install(_ controller: NSViewController) {
        addChild(controller)
        controller.view.frame = view.bounds
        controller.view.autoresizingMask = [.width, .height]
        controller.view.wantsLayer = true
        controller.view.layer?.zPosition = 2
        view.addSubview(controller.view)
    }

    /// Covers the content of `window`.
    func present(in window: NSWindow) {
        guard let content = window.contentView else { return }
        window.contentViewController?.addChild(self)
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view, positioned: .above, relativeTo: nil)
        window.makeFirstResponder(overlay?.view)
    }

    func dismissPlayer(_ completion: @escaping () -> Void) {
        if let overlay {
            overlay.view.removeFromSuperview()
            overlay.removeFromParent()
        }
        overlay = nil
        view.removeFromSuperview()
        removeFromParent()
        completion()
    }

    /// AVRoutePickerView has no API to open its menu: it is added out of
    /// sight and its button is clicked.
    func showRoutePicker(_ picker: AVRoutePickerView) {
        if picker.superview == nil {
            picker.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
            picker.alphaValue = 0.01
            view.addSubview(picker)
        }
        for case let button as NSButton in picker.subviews {
            button.performClick(nil)
        }
    }
}
#endif
