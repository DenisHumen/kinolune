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
