import SwiftUI
import UIKit

/// 【2026-12-14】建图页要强制横屏。
///
/// iOS 16+ 强制方向要**两步都做**：
/// 1. AppDelegate 的 `supportedInterfaceOrientationsFor` 报告当前允许的方向（这里由 `orientationLock` 控制）
/// 2. 对 `UIWindowScene` 发 `requestGeometryUpdate`
/// 只做第 2 步会被系统按“当前支持方向”挡回来，界面不会转。
final class AppDelegate: NSObject, UIApplicationDelegate {
    /// 默认竖屏（首页/看家/设置都是竖屏）；进建图页时临时改成 `.landscape`，退出改回来。
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
}

@main
struct ZenboHomecamApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = HomecamModel()
    @StateObject private var robot = RobotService()
    /// 相册 / 技能 / 家长监护。和上面两个一样放在 App 层，
    /// 换页签不会重建，进来过的列表和图片不会白下。
    @StateObject private var more = MoreService()
    /// 【2026-12-11 21:30】官方建图会话（8765 起会话 + 9256 信令 + SLAM user 通道）。
    @StateObject private var slam = SlamService()

    var body: some Scene {
        WindowGroup {
            RootTabs()
                .environmentObject(model)
                .environmentObject(robot)
                .environmentObject(more)
                .environmentObject(slam)
        }
    }
}
