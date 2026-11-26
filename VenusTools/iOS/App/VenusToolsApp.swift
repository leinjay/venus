import SwiftUI

@main
struct VenusToolsApp: App {
    init() {
        AppCacheMaintenance.cleanAtLaunch()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}
