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
