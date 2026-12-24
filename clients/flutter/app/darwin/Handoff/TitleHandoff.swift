// SPDX-License-Identifier: MPL-2.0
// UI-082 (ADR-NNNN): Handoff between an iPhone, an iPad and a Mac on the
// channel `app.kinolune/title_handoff` (lib/platform/title_handoff.dart):
// `set` offers the title on screen to the other devices of the iCloud
// account, `clear` ends it. What may be offered at all is decided in Dart.
//
// The activity carries the key of the title (docs/api/sync-protocol.md §7.2),
// for a film also where it is and when it was there. No name, no picture, no
// address, and nothing for search or suggestions.
import Foundation

#if os(macOS)
  import AppKit
  import FlutterMacOS
#else
  import Flutter
  import UIKit
#endif

/// The title on screen.
struct HandoffTitle: Equatable {
  /// A film that is open, at the last report of the player.
  struct Film: Equatable {
    var position: Int
    /// When it was there, ms since 1970.
    var at: Int
    var rate: Double
    var playing: Bool
    var duration: Int

    /// The player reports at least every 10 seconds: past this time it is
    /// not known to go on.
    static let longest = 30_000

    /// Where the film is at `now`.
    func moved(to now: Int) -> (position: Int, at: Int) {
      guard playing, now > at else { return (position, at) }
      let passed = min(now - at, Self.longest)
      let reached = position + Int(Double(passed) * rate)
      return (duration > 0 ? min(reached, duration) : reached, at + passed)
    }
  }

  /// In `NSUserActivityTypes` of both Info.plist files.
  static let activityType = "app.kinolune.title"

  var key: String
  /// Nil: its page is open.
  var film: Film?

  init(key: String, film: Film? = nil) {
    self.key = key
    self.film = film
  }

  init?(_ arguments: Any?) {
    guard let map = arguments as? [String: Any], let key = map["key"] as? String, !key.isEmpty
    else { return nil }
    self.key = key
    if let position = map["position"] as? Int, let at = map["at"] as? Int {
      film = Film(
        position: position, at: at, rate: map["rate"] as? Double ?? 1,
        playing: map["playing"] as? Bool ?? false, duration: map["duration"] as? Int ?? 0)
    }
  }

  func userInfo(now: Int) -> [String: Any] {
    guard let film = film else { return ["key": key] }
    let (position, at) = film.moved(to: now)
    return ["key": key, "position": position, "at": at]
  }

  /// The link that opens an activity of another device here; nil for other
  /// activities. Dart checks what is in it.
  static func link(of activity: NSUserActivity) -> String? {
    guard activity.activityType == activityType, let title = HandoffTitle(activity.userInfo)
    else { return nil }
    var link = URLComponents()
    link.scheme = "kinolune"
    link.host = "handoff"
    link.queryItems = [URLQueryItem(name: "key", value: title.key)]
    if let film = title.film {
      link.queryItems?.append(URLQueryItem(name: "t", value: String(film.position)))
      link.queryItems?.append(URLQueryItem(name: "at", value: String(film.at)))
    }
    return link.string
  }
}

final class TitleHandoffBridge: NSObject, NSUserActivityDelegate {
  static let shared = TitleHandoffBridge()

  private let make: (String) -> NSUserActivity
  private let now: () -> Int
  private var channel: FlutterMethodChannel?
  private var activity: NSUserActivity?
  /// A Mac app goes on without its window; a page nobody sees is not offered.
  private var onScreen = true

  /// The system does not say on which thread it asks for the state.
  private let lock = NSLock()
  private var title: HandoffTitle?

  init(
    make: @escaping (String) -> NSUserActivity = { NSUserActivity(activityType: $0) },
    now: @escaping () -> Int = { Int(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.make = make
    self.now = now
  }

  func attach(_ messenger: FlutterBinaryMessenger) {
    // A new engine starts with nothing on screen.
    clear()
    let channel = FlutterMethodChannel(
      name: "app.kinolune/title_handoff", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    let center = NotificationCenter.default
    center.removeObserver(self)
    #if os(macOS)
      center.addObserver(
        self, selector: #selector(shown), name: NSApplication.didBecomeActiveNotification,
        object: nil)
      center.addObserver(
        self, selector: #selector(windowShown(_:)), name: NSWindow.didBecomeKeyNotification,
        object: nil)
      center.addObserver(
        self, selector: #selector(windowClosed(_:)), name: NSWindow.willCloseNotification,
        object: nil)
    #else
      center.addObserver(
        self, selector: #selector(shown), name: UIApplication.didBecomeActiveNotification,
        object: nil)
    #endif
  }

  func handle(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "set":
      guard let title = HandoffTitle(call.arguments) else {
        result(FlutterError(code: "set", message: "no title", details: nil))
        return
      }
      set(title)
      result(nil)
    case "clear":
      clear()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - The activity, on the main thread

  private func set(_ new: HandoffTitle) {
    let old = current
    // Another title, or a film after its page: the old one is over.
    if old?.key != new.key || (old?.film == nil) != (new.film == nil) { clear() }
    current = new
    if let activity = activity {
      // The system asks for the position when another device wants it.
      activity.needsSave = true
      return
    }
    let activity = make(HandoffTitle.activityType)
    activity.isEligibleForHandoff = true
    activity.isEligibleForSearch = false
    activity.isEligibleForPublicIndexing = false
    #if os(iOS)
      activity.isEligibleForPrediction = false
    #endif
    activity.delegate = self
    activity.userInfo = new.userInfo(now: now())
    activity.needsSave = true
    self.activity = activity
    if onScreen { activity.becomeCurrent() }
  }

  private func clear() {
    current = nil
    activity?.delegate = nil
    activity?.invalidate()
    activity = nil
  }

  private var current: HandoffTitle? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return title
    }
    set {
      lock.lock()
      defer { lock.unlock() }
      title = newValue
    }
  }

  func userActivityWillSave(_ userActivity: NSUserActivity) {
    guard let title = current else { return }
    userActivity.userInfo = title.userInfo(now: now())
  }

  @objc private func shown() {
    if onScreen { activity?.becomeCurrent() }
  }

  #if os(macOS)
    @objc private func windowShown(_ note: Notification) {
      guard note.object is MainFlutterWindow else { return }
      setOnScreen(true)
    }

    @objc private func windowClosed(_ note: Notification) {
      guard note.object is MainFlutterWindow else { return }
      setOnScreen(false)
    }
  #endif

  func setOnScreen(_ on: Bool) {
    guard on != onScreen else { return }
    onScreen = on
    if on { activity?.becomeCurrent() } else { activity?.resignCurrent() }
  }
}
