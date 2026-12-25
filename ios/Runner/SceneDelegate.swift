import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  // The code on the Apple TV, read with the Camera app, opens Tama with a link of its own; every
  // other link goes the way it always did.
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
    for c in connectionOptions.urlContexts { _ = TvBridge.takes(c.url) }
    super.scene(scene, willConnectTo: session, options: connectionOptions)
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let others = URLContexts.filter { !TvBridge.takes($0.url) }
    if !others.isEmpty { super.scene(scene, openURLContexts: others) }
  }
}
