import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // UI-038: a link or file that starts the app comes with the connection.
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    LaunchLinks.shared.open(connectionOptions.urlContexts)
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
