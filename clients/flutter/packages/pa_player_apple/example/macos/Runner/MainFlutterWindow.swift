import Cocoa
import FlutterMacOS
import pa_player_apple

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    // The player's OSD engine gets the app's plugins too.
    PaPlayerApplePlugin.osdPluginRegistrant = { RegisterGeneratedPlugins(registry: $0) }

    super.awakeFromNib()
  }
}
