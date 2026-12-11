import SwiftUI

@main
struct ZenboHomecamApp: App {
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
