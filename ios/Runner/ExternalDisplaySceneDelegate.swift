import AVKit
import UIKit

/// Handles wired external displays (`UIWindowSceneSessionRoleExternalDisplay`, e.g. USB-C / HDMI)
/// so video/status renders cleanly on the external screen instead of mirroring only.
@objc(ExternalDisplaySceneDelegate)
class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private static weak var activeDelegate: ExternalDisplaySceneDelegate?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let extWindow = UIWindow(windowScene: windowScene)
        extWindow.backgroundColor = .black
        let rootVC = ExternalDisplayViewController()
        extWindow.rootViewController = rootVC
        extWindow.isHidden = false
        self.window = extWindow
        ExternalDisplaySceneDelegate.activeDelegate = self
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        if ExternalDisplaySceneDelegate.activeDelegate === self {
            ExternalDisplaySceneDelegate.activeDelegate = nil
        }
        window = nil
    }

    static var isExternalDisplayConnected: Bool {
        return activeDelegate != nil || UIScreen.screens.count > 1
    }
}

private final class ExternalDisplayViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        let label = UILabel()
        label.text = "Cracker • External Display Ready"
        label.textColor = UIColor(white: 0.7, alpha: 1.0)
        label.font = UIFont.systemFont(ofSize: 20, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)

        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}
