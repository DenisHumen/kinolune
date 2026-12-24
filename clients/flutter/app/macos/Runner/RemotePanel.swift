// SPDX-License-Identifier: MPL-2.0
// UI-051: the remote of what plays on another device, outside the window of
// the app. On a MacBook with a notch a capsule around it opens downwards
// under the pointer; on any other Mac an icon in the menu bar opens the same
// panel. The panel never takes the focus from the app the user works in, and
// the app stays alive for it while its own window is closed.
//
// Channel `app.kinolune/remote_island` (lib/remote/remote_island.dart), as
// on iOS: `show` with the state, `end`; keys go to Dart as `key`.
import Cocoa
import FlutterMacOS
import SwiftUI

/// What plays there.
struct RemoteShown: Equatable {
  var device = ""
  var name = ""
  var title = ""
  var subtitle: String?
  var positionMs = 0
  /// 0 if unknown.
  var durationMs = 0
  var playing = false
  var rate = 1.0
  /// Arrows, OK and Home work there.
  var pad = true
  /// Other devices that play: id and name.
  var others: [Other] = []
  /// When ``positionMs`` was true.
  var at = Date()

  struct Other: Equatable, Identifiable {
    var id: String
    var name: String
  }

  init?(_ args: [String: Any]) {
    guard let device = args["device"] as? String, let title = args["title"] as? String else { return nil }
    self.device = device
    self.title = title
    name = args["name"] as? String ?? ""
    subtitle = args["subtitle"] as? String
    positionMs = args["posMs"] as? Int ?? 0
    durationMs = args["durMs"] as? Int ?? 0
    playing = args["playing"] as? Bool ?? false
    rate = args["rate"] as? Double ?? 1
    pad = args["pad"] as? Bool ?? true
    others = (args["others"] as? [[String: Any]] ?? []).compactMap {
      guard let id = $0["id"] as? String else { return nil }
      return Other(id: id, name: $0["name"] as? String ?? "")
    }
  }

  func position(_ now: Date) -> Int {
    let ms = playing ? positionMs + Int(now.timeIntervalSince(at) * 1000 * rate) : positionMs
    return durationMs > 0 ? min(max(ms, 0), durationMs) : max(ms, 0)
  }
}

final class RemotePanelModel: ObservableObject {
  @Published var shown: RemoteShown?
  @Published var art: NSImage?
  /// The capsule is open (always, under the menu bar icon).
  @Published var open = false
  /// Size of the notch; nil: a panel under the menu bar icon.
  @Published var notch: CGSize?
  var labels: [String: String] = [:]
  var press: (_ key: String, _ ms: Int?) -> Void = { _, _ in }
  var select: (_ device: String) -> Void = { _ in }
  var openApp: () -> Void = {}

  func label(_ key: String) -> String { labels[key] ?? key }
}

final class RemotePanel: NSObject {
  static let shared = RemotePanel()

  private let model = RemotePanelModel()
  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?
  private var panel: NSPanel?
  private var statusItem: NSStatusItem?
  private var clicks: Any?
  private var hover: Timer?
  private var quit: Timer?

  /// The user closed the window. One that is hidden with the app (⌘H) or in
  /// the Dock is not on the screen either, but still open (BUG-263).
  private var closed = false
  private var alone: Bool { !active && closed && window?.isVisible != true }

  /// How long the app stays after the end, and how it goes (tests).
  var patience: TimeInterval = 120
  var terminate: () -> Void = { NSApp.terminate(nil) }

  /// Something plays elsewhere: the app stays when its window is closed.
  var active: Bool { model.shown != nil }

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    let channel = FlutterMethodChannel(
      name: "app.kinolune/remote_island", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "show":
        if let args = call.arguments as? [String: Any] { self?.show(args) }
        result(nil)
      case "end":
        self?.end()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    model.press = { [weak self] key, ms in
      guard let device = self?.model.shown?.device else { return }
      var args: [String: Any] = ["device": device, "key": key]
      if let ms { args["ms"] = ms }
      self?.channel?.invokeMethod("key", arguments: args)
    }
    model.select = { [weak self] in
      self?.channel?.invokeMethod("select", arguments: ["device": $0])
    }
    model.openApp = { [weak self] in
      guard let self, let device = self.model.shown?.device else { return }
      self.close()
      NSApp.activate(ignoringOtherApps: true)
      self.window?.makeKeyAndOrderFront(nil)
      var link = URLComponents()
      link.scheme = "kinolune"
      link.host = "remote"
      link.path = "/" + device
      if let url = link.url?.absoluteString { LaunchLinks.shared.open([url]) }
    }
    for (name, closed) in [
      (NSWindow.willCloseNotification, true), (NSWindow.didBecomeKeyNotification, false),
    ] {
      NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
        [weak self] _ in self?.closed = closed
      }
    }
    // A display was plugged in, the lid closed: the notch came or went.
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in
      guard let self, self.active else { return }
      self.remove()
      self.place()
    }
  }

  // MARK: State

  private func show(_ args: [String: Any]) {
    guard let shown = RemoteShown(args) else { return }
    quit?.invalidate()
    quit = nil
    model.labels = args["labels"] as? [String: String] ?? model.labels
    if let png = (args["art"] as? FlutterStandardTypedData)?.data {
      model.art = NSImage(data: png)
    } else if shown.title != model.shown?.title {
      model.art = nil
    }
    model.shown = shown
    place()
  }

  func end() {
    model.shown = nil
    model.art = nil
    remove()
    // The app was kept only for the panel. A TV that just lost the network
    // comes back within the time.
    guard quit == nil, alone else { return }
    quit = Timer.scheduledTimer(withTimeInterval: patience, repeats: false) { [weak self] _ in
      guard let self, self.alone else { return }
      self.terminate()
    }
  }

  // MARK: Windows

  /// The screen with a notch and the notch's size.
  private static func notched() -> (NSScreen, CGSize)? {
    for screen in NSScreen.screens where screen.safeAreaInsets.top > 0 {
      let left = screen.auxiliaryTopLeftArea?.width ?? 0
      let right = screen.auxiliaryTopRightArea?.width ?? 0
      let width = screen.frame.width - left - right
      if left > 0, right > 0, width > 0 {
        return (screen, CGSize(width: width, height: screen.safeAreaInsets.top))
      }
    }
    #if DEBUG
    // `-remote-notch YES`: the capsule on a Mac without a notch.
    if UserDefaults.standard.bool(forKey: "remote-notch"), let screen = NSScreen.main {
      return (screen, CGSize(width: 200, height: 32))
    }
    #endif
    return nil
  }

  private func place() {
    if let (screen, notch) = Self.notched() {
      guard panel == nil else { return }
      model.notch = notch
      model.open = false
      let panel = makePanel()
      let size = RemotePanelView.size(open: true, notch: notch)
      panel.setFrame(
        NSRect(
          x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - size.height,
          width: size.width, height: size.height), display: true)
      panel.ignoresMouseEvents = true
      panel.orderFrontRegardless()
      self.panel = panel
      // The panel is as large as the open one; the pointer counts only over
      // what is drawn, the rest belongs to the windows below.
      let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.followPointer() }
      RunLoop.main.add(timer, forMode: .common)
      hover = timer
      return
    }
    model.notch = nil
    model.open = true
    if statusItem == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.target = self
      item.button?.action = #selector(toggle)
      statusItem = item
    }
    let playing = model.shown?.playing ?? false
    statusItem?.button?.image = NSImage(
      systemSymbolName: playing ? "play.tv.fill" : "play.tv",
      accessibilityDescription: model.label("remote"))
    statusItem?.button?.toolTip = model.shown?.title
  }

  private var away = 0

  private func followPointer() {
    guard let panel, let notch = model.notch else { return }
    let size = RemotePanelView.size(open: model.open, notch: notch)
    let drawn = NSRect(
      x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - size.height,
      width: size.width, height: size.height)
    // The top row of pixels is outside of a half-open rectangle.
    let over = drawn.insetBy(dx: 0, dy: -1).contains(NSEvent.mouseLocation)
    if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
    away = over ? 0 : away + 1
    if over, !model.open { model.open = true }
    // Held: the timeline is being dragged.
    if away > 4, model.open, NSEvent.pressedMouseButtons == 0 { model.open = false }
  }

  @objc private func toggle() {
    if panel != nil { return close() }
    guard let button = statusItem?.button, let from = button.window else { return }
    let panel = makePanel()
    panel.hasShadow = true
    let size = RemotePanelView.size(open: true, notch: nil)
    let anchor = from.convertToScreen(button.convert(button.bounds, to: nil))
    let area = (from.screen ?? NSScreen.main)?.visibleFrame ?? anchor
    let x = min(max(anchor.midX - size.width / 2, area.minX + 8), area.maxX - size.width - 8)
    panel.setFrame(
      NSRect(x: x, y: anchor.minY - 6 - size.height, width: size.width, height: size.height),
      display: true)
    panel.orderFrontRegardless()
    self.panel = panel
    clicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) {
      [weak self] _ in self?.close()
    }
  }

  /// The panel under the icon goes, the capsule folds.
  private func close() {
    guard model.notch == nil else {
      model.open = false
      return
    }
    if let clicks { NSEvent.removeMonitor(clicks) }
    clicks = nil
    panel?.orderOut(nil)
    panel = nil
  }

  private func remove() {
    hover?.invalidate()
    hover = nil
    if let clicks { NSEvent.removeMonitor(clicks) }
    clicks = nil
    panel?.orderOut(nil)
    panel = nil
    if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    statusItem = nil
  }

  private func makePanel() -> NSPanel {
    let panel = QuietPanel(
      contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.contentView = FirstClickView(rootView: RemotePanelView(model: model))
    return panel
  }
}

/// Never the key window: typing goes on in the app below.
private final class QuietPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Its buttons work with the first click although another app is active.
private final class FirstClickView<Content: View>: NSHostingView<Content> {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
