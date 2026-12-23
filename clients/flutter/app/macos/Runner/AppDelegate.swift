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

  /// UI-078: started titles, Search and Play/Pause above the system's items.
  override func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    return DockMenu.shared.menu()
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
