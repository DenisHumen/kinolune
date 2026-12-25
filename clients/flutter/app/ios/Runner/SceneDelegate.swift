import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // UI-038: a link or file that starts the app comes with the connection.
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    WindowControls.shared.limit(scene)
    LaunchLinks.shared.open(connectionOptions.urlContexts)
    // UI-077: a title found in Spotlight; UI-082: one of another device.
    connectionOptions.userActivities.compactMap(SystemLink.of).forEach(SystemLink.open)
    // UI-078: a quick action of the icon that starts the app.
    if let item = connectionOptions.shortcutItem { QuickActions.shared.perform(item) }
  }

  // UI-077: the same while the app runs.
  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    guard let link = SystemLink.of(userActivity) else {
      super.scene(scene, continue: userActivity)
      return
    }
    SystemLink.open(link)
  }

  // UI-078: a quick action while the app runs.
  override func windowScene(
    _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    if QuickActions.shared.perform(shortcutItem) {
      completionHandler(true)
    } else {
      super.windowScene(
        windowScene, performActionFor: shortcutItem, completionHandler: completionHandler)
    }
  }

  // A link or file while the app runs.
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    super.scene(scene, openURLContexts: URLContexts)
    LaunchLinks.shared.open(URLContexts)
  }
}

/// The screen of the app (Main.storyboard). After a launch without a window
/// (downloads, NET-022; the car, MUS-014) Dart already runs in an engine without
/// a screen, and this one shows it: see AppEngine.
final class MainViewController: FlutterViewController {
  // UI-080: the fold of a half-open iPhone Duo.
  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    DeviceFold.shared.watch(view)
  }

  // UI-081: the buttons of an iPad window over the corner.
  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    WindowControls.shared.update(view)
  }

  required init(coder: NSCoder) {
    if let engine = AppEngine.shared.withoutScreen {
      super.init(engine: engine, nibName: nil, bundle: nil)
    } else {
      super.init(coder: coder)
    }
  }

  /// The engine of the storyboard may go on without this screen: in the car
  /// the music plays on when iOS takes the window away (AppEngine keeps it).
  override var engineAllowHeadlessExecution: Bool { true }

  override func viewDidLoad() {
    super.viewDidLoad()
    AppEngine.shared.shown(engine)
  }
}
