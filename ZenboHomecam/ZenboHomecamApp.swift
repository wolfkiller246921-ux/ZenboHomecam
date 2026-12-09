import SwiftUI

@main
struct ZenboHomecamApp: App {
    @StateObject private var model = HomecamModel()
    @StateObject private var robot = RobotService()

    var body: some Scene {
        WindowGroup {
            RootTabs()
                .environmentObject(model)
                .environmentObject(robot)
        }
    }
}
