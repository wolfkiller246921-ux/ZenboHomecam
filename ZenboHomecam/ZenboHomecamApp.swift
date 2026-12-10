import SwiftUI

@main
struct ZenboHomecamApp: App {
    @StateObject private var model = HomecamModel()
    @StateObject private var robot = RobotService()
    /// 相册 / 技能 / 家长监护。和上面两个一样放在 App 层，
    /// 换页签不会重建，进来过的列表和图片不会白下。
    @StateObject private var more = MoreService()

    var body: some Scene {
        WindowGroup {
            RootTabs()
                .environmentObject(model)
                .environmentObject(robot)
                .environmentObject(more)
        }
    }
}
