import Cocoa
import FlutterMacOS

/// PLAY-APL-009 on the channel `app.kinolune/display` (pa_player,
/// display_match.dart): the refresh rate of the monitor under the window.
/// `state` tells the mode and the rates it can do at this resolution, `set`
/// takes one of them, `restore` puts the first one back. The change belongs to
/// this process: macOS undoes it by itself when the app ends, however it ends.
final class DisplayRate {
  static let shared = DisplayRate()

  private var channel: FlutterMethodChannel?
  private weak var window: NSWindow?
  private var original: (display: CGDirectDisplayID, mode: CGDisplayMode)?
  /// A change takes a second or two, the film goes on meanwhile.
  private let queue = DispatchQueue(label: "app.kinolune.display")

  func attach(_ messenger: FlutterBinaryMessenger, window: NSWindow) {
    self.window = window
    let channel = FlutterMethodChannel(
      name: "app.kinolune/display", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "state":
        result(self.state())
      case "set":
        let rate = (call.arguments as? [String: Any])?["rate"] as? Double
        guard let rate, let display = self.display else { return result(false) }
        self.queue.async {
          let done = self.set(rate, on: display)
          DispatchQueue.main.async { result(done) }
        }
      case "restore":
        self.queue.async {
          self.restore()
          DispatchQueue.main.async { result(nil) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
  }

  private var display: CGDirectDisplayID? {
    window?.screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
      as? CGDirectDisplayID
  }

  private func state() -> [String: Any]? {
    // 0: a display that does not tell its rate.
    guard let window, let display, let mode = CGDisplayCopyDisplayMode(display),
      mode.refreshRate > 0
    else { return nil }
    return [
      "fullscreen": window.styleMask.contains(.fullScreen),
      "width": mode.pixelWidth,
      "height": mode.pixelHeight,
      "rate": mode.refreshRate,
      "rates": Self.modes(of: display, like: mode).map(\.refreshRate),
    ]
  }

  /// The modes that differ from [mode] in the rate only.
  private static func modes(
    of display: CGDirectDisplayID, like mode: CGDisplayMode
  ) -> [CGDisplayMode] {
    // With the Retina ones: the current mode is usually one of them.
    let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
    let all = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode]
    return (all ?? []).filter {
      $0.width == mode.width && $0.height == mode.height
        && $0.pixelWidth == mode.pixelWidth && $0.pixelHeight == mode.pixelHeight
        && $0.refreshRate > 0 && $0.isUsableForDesktopGUI()
    }
  }

  private func set(_ rate: Double, on display: CGDirectDisplayID) -> Bool {
    // The film moved to another monitor: the first one is done with.
    if let original, original.display != display { restore() }
    guard let before = CGDisplayCopyDisplayMode(display),
      let mode = Self.modes(of: display, like: before)
        .first(where: { $0.refreshRate == rate }),
      CGDisplaySetDisplayMode(display, mode, nil) == .success
    else { return false }
    if original == nil { original = (display, before) }
    return true
  }

  private func restore() {
    guard let original else { return }
    self.original = nil
    CGDisplaySetDisplayMode(original.display, original.mode, nil)
  }
}
