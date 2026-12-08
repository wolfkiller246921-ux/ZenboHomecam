import SwiftUI

@main
struct ZenboHomecamApp: App {
    @StateObject private var model = HomecamModel()

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(model)
        }
    }
}
