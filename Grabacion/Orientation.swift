import UIKit

/// Keeps the interface as it is while a video or broadcast runs: their orientation is fixed at start.
@MainActor
final class OrientationDelegate: NSObject, UIApplicationDelegate {
    private static var held: UIInterfaceOrientationMask?

    static func hold(_ on: Bool) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        held = if !on {
            nil
        } else {
            switch scene.interfaceOrientation {
            case .landscapeLeft: .landscapeLeft
            case .landscapeRight: .landscapeRight
            default: .portrait
            }
        }
        scene.windows.forEach { $0.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations() }
    }

    func application(
        _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.held ?? .allButUpsideDown
    }
}
