import UIKit

/// The app stays upright, except while one video has the whole screen. The rotation lock of the iPhone still counts.
@MainActor
enum ScreenRotation {
    static var isAllowed = false {
        didSet {
            guard self.isAllowed != oldValue else {
                return
            }
            for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
                for window in scene.windows {
                    var controller = window.rootViewController
                    while let current = controller {
                        current.setNeedsUpdateOfSupportedInterfaceOrientations()
                        controller = current.presentedViewController
                    }
                }
                if !self.isAllowed {
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
                }
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// Counts instead of what the Info.plist says.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return ScreenRotation.isAllowed ? .allButUpsideDown : .portrait
    }
}
