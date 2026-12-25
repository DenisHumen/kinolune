// SPDX-License-Identifier: MPL-2.0
import Cocoa
import FlutterMacOS
import QuartzCore

/// PLAY-DSK-003 on the channel `app.kinolune/video_window` (pa_player,
/// hdr_window.dart): HDR films and Dolby Vision profile 5. Flutter draws in
/// 8-bit SDR, so libmpv draws into a Metal layer below the Flutter view, and
/// the view lets it through where it leaves its pixels transparent. macOS
/// shows the layer as bright as the display can, in a window as well, next to
/// an interface of the usual brightness.
///
/// - `hdr`: the display can go brighter than the white of the interface;
/// - `open`: the layer for libmpv (`--wid`), `close` takes it away;
/// - `place`: where the picture is, in pixels of the Flutter view;
/// - `changed` goes to Dart when the window has another display.
final class VideoLayer: NSObject {
  static let shared = VideoLayer()

  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?
  private weak var flutter: FlutterViewController?
  private var host: VideoHostView?
  private var observers: [NSObjectProtocol] = []

  func attach(
    _ messenger: FlutterBinaryMessenger, window: NSWindow, flutter: FlutterViewController
  ) {
    self.window = window
    self.flutter = flutter
    let channel = FlutterMethodChannel(
      name: "app.kinolune/video_window", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let args = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "hdr":
        result(self.hdr)
      case "open":
        result(self.open())
      case "place":
        self.host?.place(args)
        result(nil)
      case "close":
        // The one that is meant: another film may have the layer by now.
        if (args["handle"] as? NSNumber)?.intValue == self.host?.handle { self.close() }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    observers = [
      (NSWindow.didChangeScreenNotification, window as Any?),
      (NSApplication.didChangeScreenParametersNotification, nil),
    ].map { name, object in
      NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
        [weak self] _ in self?.channel?.invokeMethod("changed", arguments: nil)
      }
    }
  }

  /// What the display can do, not what it does now: it goes brighter only
  /// once something asks for it.
  private var hdr: Bool {
    let screen = window?.screen ?? NSScreen.main
    return (screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
  }

  private func open() -> Int {
    close()
    guard let flutter, let content = flutter.view.superview else { return 0 }
    let host = VideoHostView(frame: flutter.view.frame)
    content.addSubview(host, positioned: .below, relativeTo: flutter.view)
    flutter.backgroundColor = .clear
    self.host = host
    return host.handle
  }

  private func close() {
    guard let host else { return }
    // libmpv keeps the layer itself for as long as it draws.
    host.removeFromSuperview()
    self.host = nil
    // Unless the film of our own engine lies there (PLAY-APL-014).
    if let flutter, flutter.view.superview?.subviews.first === flutter.view {
      flutter.backgroundColor = .black
    }
  }
}

/// Black behind the picture; the picture may be larger (zoom) and is cut.
private final class VideoHostView: NSView {
  private let picture = VideoLayerView()

  var handle: Int { Int(bitPattern: Unmanaged.passUnretained(picture.metal).toOpaque()) }

  /// As Flutter counts: from the top.
  override var isFlipped: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    autoresizingMask = [.width, .height]
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    layer?.masksToBounds = true
    picture.frame = bounds
    picture.autoresizingMask = [.width, .height]
    addSubview(picture)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  func place(_ args: [String: Any]) {
    let n = { (key: String) in CGFloat((args[key] as? NSNumber)?.doubleValue ?? 0) }
    let scale = window?.backingScaleFactor ?? 1
    let rect = NSRect(
      x: n("x") / scale, y: n("y") / scale,
      width: n("width") / scale, height: n("height") / scale)
    if !rect.isEmpty { picture.frame = rect }
  }
}

private final class VideoLayerView: NSView {
  let metal = VideoMetalLayer()

  override init(frame: NSRect) {
    super.init(frame: frame)
    metal.framebufferOnly = true
    metal.backgroundColor = NSColor.black.cgColor
    layer = metal
    wantsLayer = true
    fit()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    fit()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    fit()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    fit()
  }

  /// libmpv takes the size of its picture from the layer.
  private func fit() {
    let scale = window?.backingScaleFactor ?? 1
    metal.contentsScale = scale
    let pixels = CGSize(
      width: max(2, (bounds.width * scale).rounded()),
      height: max(2, (bounds.height * scale).rounded()))
    if metal.drawableSize != pixels { metal.drawableSize = pixels }
  }
}

/// MoltenVK sets 1×1 to push a frame out: ignored, or the picture flickers
/// (as AlphaPlayerKit's `MPVMetalLayer`).
private final class VideoMetalLayer: CAMetalLayer {
  override var drawableSize: CGSize {
    get { super.drawableSize }
    set { if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue } }
  }

  /// MoltenVK sets it on the thread of libmpv. Core Animation takes it over
  /// from the main thread only: otherwise the film keeps the brightness of an
  /// SDR one. Not `sync`: the main thread may be waiting for libmpv.
  override var wantsExtendedDynamicRangeContent: Bool {
    get { super.wantsExtendedDynamicRangeContent }
    set {
      if Thread.isMainThread {
        super.wantsExtendedDynamicRangeContent = newValue
      } else {
        DispatchQueue.main.async { super.wantsExtendedDynamicRangeContent = newValue }
      }
    }
  }
}
