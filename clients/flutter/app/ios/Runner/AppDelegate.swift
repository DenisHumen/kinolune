import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // UI-038: kinolune:// links and files from «Files» for Dart.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KinoluneLaunchLinks") {
      LaunchLinks.shared.attach(registrar.messenger())
    }
    // UI-038: the core's passwords and tokens in the Keychain.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KinoluneKeychainSecrets") {
      KeychainSecrets.shared.attach(registrar.messenger())
    }
  }
}

/// UI-038 (ADR-0117): `kinolune://` links (Info.plist `CFBundleURLTypes`)
/// and files opened with Kinolune from «Files» or the share sheet
/// (`CFBundleDocumentTypes`) go to Dart on the channel `app.kinolune/links`
/// (lib/platform/app_links.dart), as on macOS: `open` with the links while
/// Dart listens, `take` for those that came before.
final class LaunchLinks: NSObject {
  static let shared = LaunchLinks()

  private var channel: FlutterMethodChannel?
  private var pending: [String] = []
  /// Files opened in place stay readable while the app runs.
  private var scoped: [URL] = []

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "take", let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(self.pending)
      self.pending.removeAll()
    }
    self.channel = channel
  }

  /// URLs of a scene: links as they are, files as `file://` URIs. A file
  /// opened in place (LSSupportsOpeningDocumentsInPlace) is outside the
  /// sandbox: its security scope stays open for the player.
  func open(_ contexts: Set<UIOpenURLContext>) {
    var args: [String] = []
    for context in contexts {
      let url = context.url
      if url.isFileURL {
        if context.options.openInPlace, url.startAccessingSecurityScopedResource() {
          scoped.append(url)
        }
        args.append(url.absoluteString)
      } else {
        args.append(url.absoluteString)
      }
    }
    open(args)
  }

  func open(_ args: [String]) {
    guard !args.isEmpty else { return }
    guard let channel = channel else {
      pending.append(contentsOf: args)
      return
    }
    // Dart answers true once it took them; otherwise they wait for `take`.
    channel.invokeMethod("open", arguments: args) { [weak self] result in
      if (result as? Bool) != true {
        self?.pending.append(contentsOf: args)
      }
    }
  }
}
