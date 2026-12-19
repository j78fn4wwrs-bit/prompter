import SwiftUI
import UIKit

/// Second-screen scene delegate for AirPlay and wired external displays
/// (UIWindowSceneSessionRoleExternalDisplayNonInteractive).
@MainActor
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var sceneID: String?

    func scene(_ scene: UIScene,
               willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let id = session.persistentIdentifier
        sceneID = id
        ExternalDisplayCoordinator.shared.registerScene(id: id)

        let externalWindow = UIWindow(windowScene: windowScene)
        externalWindow.rootViewController = UIHostingController(
            rootView: ExternalDisplayPrompterView(coordinator: ExternalDisplayCoordinator.shared)
        )
        externalWindow.isHidden = false
        window = externalWindow
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if let id = sceneID {
            ExternalDisplayCoordinator.shared.unregisterScene(id: id)
            sceneID = nil
        }
        window?.isHidden = true
        window = nil
    }
}
