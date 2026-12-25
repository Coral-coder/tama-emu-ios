import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    true
  }
}

/// Tama on the Apple TV: the Paradise emulator, full screen, playing the Tama of the iPhone.
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private let root = RootController()

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
    guard let s = scene as? UIWindowScene else { return }
    let w = UIWindow(windowScene: s)
    w.rootViewController = root
    w.makeKeyAndVisible()
    window = w
  }

  func sceneWillEnterForeground(_ scene: UIScene) { root.open() }
  func sceneDidBecomeActive(_ scene: UIScene) { root.keepAwake(true) }
  func sceneWillResignActive(_ scene: UIScene) { root.keepAwake(false) }
  func sceneDidEnterBackground(_ scene: UIScene) { root.close() }
}
