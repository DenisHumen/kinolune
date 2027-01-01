import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // NET-022, MUS-014: Dart also runs without a window.
    AppEngine.shared.registerPlugins = { [weak self] in self?.register($0) }
    // NET-022: downloads while the app is not on the screen.
    BackgroundDownloads.shared.start()
    // EXT-002: a key of the watch may be what started the app.
    WatchBridge.shared.start()
    // EXT-003: taps and buttons of notifications come here. Before the end
    // of the launch: one of them may be what started the app.
    UNUserNotificationCenter.current().delegate = self
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    register(engineBridge.pluginRegistry)
  }

  /// The plugins and channels of the app on its engine.
  private func register(_ registry: FlutterPluginRegistry) {
    GeneratedPluginRegistrant.register(with: registry)
    // UI-038: kinolune:// links and files from «Files» for Dart.
    if let registrar = registry.registrar(forPlugin: "KinoluneLaunchLinks") {
      LaunchLinks.shared.attach(registrar.messenger())
    }
    // UI-038: the core's passwords and tokens in the Keychain.
    if let registrar = registry.registrar(forPlugin: "KinoluneKeychainSecrets") {
      KeychainSecrets.shared.attach(registrar.messenger())
    }
    // BUG-445: subtitles look as the system settings say.
    if let registrar = registry.registrar(forPlugin: "KinoluneCaptionStyle") {
      CaptionStyleBridge.shared.attach(registrar.messenger())
    }
    // BUG-216: folders outside the app.
    if let registrar = registry.registrar(forPlugin: "KinoluneFolderAccess") {
      FolderAccess.shared.attach(registrar.messenger())
    }
    // BUG-458: «Share» of a card and of a clip.
    if let registrar = registry.registrar(forPlugin: "KinoluneShareSheet") {
      ShareSheet.shared.attach(registrar.messenger())
    }
    // BUG-730: AirPlay for the cast button.
    if let registrar = registry.registrar(forPlugin: "KinoluneAirPlay") {
      AirPlayBridge.shared.attach(registrar.messenger())
    }
    // DSN-031: the system «Reduce Transparency» flag for the glass.
    if let registrar = registry.registrar(forPlugin: "KinoluneTransparency") {
      SystemTransparency.shared.attach(registrar.messenger())
    }
    // UI-080: the fold of an iPhone Duo.
    if let registrar = registry.registrar(forPlugin: "KinoluneFold") {
      DeviceFold.shared.attach(registrar.messenger())
    }
    // UI-081: the menu bar of an iPad, and the buttons of its window.
    if let registrar = registry.registrar(forPlugin: "KinoluneAppMenu") {
      AppMenu.shared.attach(registrar.messenger())
      WindowControls.shared.attach(registrar.messenger())
    }
    // UI-050: the remote in the Dynamic Island.
    if let registrar = registry.registrar(forPlugin: "KinoluneRemoteIsland") {
      RemoteIsland.shared.attach(registrar.messenger())
    }
    // EXT-002: the remote on an Apple Watch.
    if let registrar = registry.registrar(forPlugin: "KinoluneWatchRemote") {
      WatchBridge.shared.attach(registrar.messenger())
    }
    // UI-040: «Continue Watching» on the home screen.
    if let registrar = registry.registrar(forPlugin: "KinoluneContinueWidget") {
      ContinueWidgetBridge.shared.attach(registrar.messenger())
    }
    // UI-077: the library for Siri, Shortcuts and Spotlight.
    if let registrar = registry.registrar(forPlugin: "KinoluneSystemIndex") {
      SystemIndexBridge.shared.attach(registrar.messenger())
    }
    // UI-082: the title on screen for the other devices (Handoff).
    if let registrar = registry.registrar(forPlugin: "KinoluneTitleHandoff") {
      TitleHandoffBridge.shared.attach(registrar.messenger())
    }
    // UI-078: the quick actions of the icon and the button of Control Center.
    if let registrar = registry.registrar(forPlugin: "KinoluneQuickActions") {
      QuickActions.shared.attach(registrar.messenger())
    }
    // SUB-046: the system window of Sign in with Apple.
    if let registrar = registry.registrar(forPlugin: "KinoluneAppleSignIn") {
      AppleSignInBridge.shared.attach(registrar)
    }
    // SUB-013: APNs token and the pushes received while the app was closed.
    if let registrar = registry.registrar(forPlugin: "KinolunePush") {
      PushBridge.shared.attach(registrar.messenger())
    }
    // NET-022: the download queue, for the time the app is not on the screen.
    if let registrar = registry.registrar(forPlugin: "KinoluneDownloads") {
      BackgroundDownloads.shared.attach(registrar.messenger())
    }
    // MUS-014: the music library in the car.
    if let registrar = registry.registrar(forPlugin: "KinoluneCarPlay") {
      CarScreen.shared.attach(registrar.messenger())
    }
  }

  // UI-081: the menu bar and the shortcuts under ⌘.
  override func buildMenu(with builder: any UIMenuBuilder) {
    super.buildMenu(with: builder)
    AppMenu.shared.build(with: builder)
  }

  override func validate(_ command: UICommand) {
    super.validate(command)
    AppMenu.shared.validate(command)
  }

  // SUB-013: the APNs device token.
  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    PushBridge.shared.setToken(deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  // SUB-013: a push of ours while the app is in front: the app shows the real
  // notice itself, so the neutral one is not shown.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if let k = PushBridge.sealed(notification.request.content.userInfo) {
      PushBridge.shared.received(k)
      completionHandler([])
      return
    }
    super.userNotificationCenter(center, willPresent: notification) { options in
      // EXT-003: only for the list, the app shows its own banner: no sound.
      completionHandler(options.contains(.banner) ? options : options.subtracting(.sound))
    }
  }

  // SUB-013: a tap on a push of ours. EXT-003: the buttons.
  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let info = response.notification.request.content.userInfo
    if let k = PushBridge.sealed(info) {
      if !PushBridge.shown(info) { PushBridge.shared.received(k) }
      // The plugin says nothing about a notification that is not its own.
      completionHandler()
      return
    }
    if NoticeActions.shared.take(response, done: completionHandler) { return }
    super.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
  }
}

/// DSN-031 (ADR-0232 №5): Settings → Accessibility → Display & Text Size →
/// «Reduce Transparency» on the channel `app.kinolune/transparency`
/// (lib/platform/system_transparency.dart): `get` answers the flag,
/// `changed` sends a new one while the app runs.
final class SystemTransparency: NSObject {
  static let shared = SystemTransparency()

  private var channel: FlutterMethodChannel?
  private var observer: NSObjectProtocol?

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "app.kinolune/transparency", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "get" else {
        result(FlutterMethodNotImplemented)
        return
      }
      result(UIAccessibility.isReduceTransparencyEnabled)
    }
    self.channel = channel
    if observer == nil {
      observer = NotificationCenter.default.addObserver(
        forName: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
        object: nil, queue: .main
      ) { [weak self] _ in
        self?.channel?.invokeMethod(
          "changed", arguments: UIAccessibility.isReduceTransparencyEnabled)
      }
    }
  }
}

/// UI-038 (ADR-0117): `kinolune://` links (Info.plist `CFBundleURLTypes`)
/// and files opened with Kinolune from «Files» or the share sheet
/// (`CFBundleDocumentTypes`) go to Dart on the channel `app.kinolune/links`
/// (lib/platform/app_links.dart), as on macOS: `open` with the links while
/// Dart listens, `take` for those that came before.
///
/// BUG-097: a link that starts the app comes with the scene's connection,
/// while the engine may not run Dart yet; a message sent then is dropped
/// without an answer. So nothing is sent before Dart's first `take` (its
/// handler is set by then): links wait in `pending` until it asks.
final class LaunchLinks: NSObject {
  static let shared = LaunchLinks()

  private var channel: FlutterMethodChannel?
  private var pending: [String] = []
  /// Dart has asked for `take`: it listens, and `open` reaches it (or the
  /// channel buffer while one shell gives way to the next).
  private var dartListens = false
  /// Files opened in place stay readable while the app runs.
  private var scoped: [URL] = []

  func attach(_ messenger: FlutterBinaryMessenger) {
    // A new engine runs a new isolate: it does not listen until its own
    // first `take`, so links wait in `pending` again (kept as they are).
    dartListens = false
    let channel = FlutterMethodChannel(
      name: "app.kinolune/links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "take", let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.dartListens = true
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
    guard let channel = channel, dartListens else {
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
