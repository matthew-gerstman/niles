import UIKit

/// Catalyst requires a scene. Do not create a UIWindow. AppKit owns the
/// menu and suppresses the separate native window created by Catalyst.
final class NilesMenubarSceneDelegate: NSObject, UIWindowSceneDelegate {}
