import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // UI-051: the remote in the notch or the menu bar works without the
    // window; the app quits when nothing plays there any more.
    return !RemotePanel.shared.active
  }

  /// BUG-263: Flutter answers «not now» and quits by itself later. For macOS
  /// that is a refusal, and it calls the restart off: «later» instead.
  override func applicationShouldTerminate(
    _ sender: NSApplication
  ) -> NSApplication.TerminateReply {
    guard SessionEnd.isAsked(by: NSAppleEventManager.shared().currentAppleEvent),
      SessionEnd.shared.ask({ sender.reply(toApplicationShouldTerminate: $0) })
    else { return super.applicationShouldTerminate(sender) }
    return .terminateLater
  }

  /// The Dock icon brings the closed window back.
  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    // Not [flag]: the remote's capsule (UI-051) is a visible window, too.
    for case let window as MainFlutterWindow in sender.windows where !window.isVisible {
      window.makeKeyAndOrderFront(nil)
    }
    return true
  }

  /// UI-077: a title found in Spotlight opens its page; UI-082: so does one
  /// that another device hands over.
  override func application(
    _ application: NSApplication, continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([NSUserActivityRestoring]) -> Void
  ) -> Bool {
    guard let link = SystemLink.of(userActivity) else { return false }
    SystemLink.open(link)
    return true
  }

  /// UI-078: started titles, Search and Play/Pause above the system's items.
  override func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    return DockMenu.shared.menu()
  }

  /// UI-079: files from the Finder and the Dock icon, and `kinolune://` links.
  override func application(_ application: NSApplication, open urls: [URL]) {
    LaunchLinks.shared.open(urls: urls)
    // The Dock lists recent files past App Lock and the profiles. After this
    // event: the system may add the files once we return.
    DispatchQueue.main.async { NSDocumentController.shared.clearRecentDocuments(nil) }
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}

/// BUG-263: Restart, Shut Down and Log Out ask every app to quit and wait for
/// its answer. Dart gets the same question as for ⌘Q (`System.requestAppExit`)
/// and first saves and stops the players.
final class SessionEnd: NSObject {
  static let shared = SessionEnd()

  private var channel: FlutterMethodChannel?
  private var answer: ((Bool) -> Void)?
  private var limit: Timer?

  /// Dart gives a player 3 seconds. The Mac does not wait for ever.
  var patience: TimeInterval = 4

  func attach(_ messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(
      name: "flutter/platform", binaryMessenger: messenger,
      codec: FlutterJSONMethodCodec.sharedInstance())
  }

  /// The quit [event] comes with a reason: the session ends. ⌘Q, the Dock and
  /// scripts give none.
  static func isAsked(by event: NSAppleEventDescriptor?) -> Bool {
    guard let event, event.eventClass == AEEventClass(kCoreEventClass),
      event.eventID == AEEventID(kAEQuitApplication)
    else { return false }
    // The SDK calls it a property in one header and a parameter in another.
    let reason = AEKeyword(kAEQuitReason)
    return event.attributeDescriptor(forKeyword: reason) != nil
      || event.paramDescriptor(forKeyword: reason) != nil
  }

  /// [answer] is called once, later. False: there is nobody to ask.
  func ask(_ answer: @escaping (Bool) -> Void) -> Bool {
    guard let channel else { return false }
    let asked = self.answer != nil
    self.answer = answer
    if asked { return true }
    // The wait runs in a mode of its own, one of the common ones.
    let limit = Timer(timeInterval: patience, repeats: false) { [weak self] _ in
      self?.finish(true)
    }
    RunLoop.main.add(limit, forMode: .common)
    self.limit = limit
    channel.invokeMethod("System.requestAppExit", arguments: nil) { [weak self] reply in
      let response = (reply as? [String: Any])?["response"] as? String
      self?.finish(response != "cancel")
    }
    return true
  }

  private func finish(_ quit: Bool) {
    limit?.invalidate()
    limit = nil
    let answer = self.answer
    self.answer = nil
    answer?(quit)
  }
}
