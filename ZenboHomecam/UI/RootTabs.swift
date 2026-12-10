import SwiftUI

struct RootTabs: View {
    @EnvironmentObject private var robot: RobotService
    @EnvironmentObject private var homecam: HomecamModel
    @EnvironmentObject private var more: MoreService

    var body: some View {
        TabView {
            HomeView()
                .tabItem { Label("看家", systemImage: "video.fill") }
            MusicTab()
                .tabItem { Label("音乐", systemImage: "music.note") }
            VideoTab()
                .tabItem { Label("视频", systemImage: "play.rectangle.fill") }
            MoreTab()
                .tabItem { Label("更多", systemImage: "square.grid.2x2.fill") }
            SettingsTab()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
        .task {
            if !robot.connected {
                await robot.connect()
            }
            if homecam.phase == .idle {
                homecam.toggleConnection()
            }
        }
    }
}
