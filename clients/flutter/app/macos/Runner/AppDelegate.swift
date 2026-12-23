import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // UI-051: the remote in the notch or the menu bar works without the
    // window; the app quits when nothing plays there any more.
    return !RemotePanel.shared.active
  }

  /// The Dock icon brings the closed window back.
  override func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    if !flag {
      for case let window as MainFlutterWindow in sender.windows { window.makeKeyAndOrderFront(nil) }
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

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
