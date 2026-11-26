import SwiftUI

struct WatchContentView: View {
    @StateObject private var store = WatchTaskStore()
    @StateObject private var recordingStore = WatchRecordingStore()

    var body: some View {
        TabView {
            WatchTaskHomeView(store: store).tag(0)
            NavigationStack { WatchRecordingView(store: recordingStore, reminderStore: store) }.tag(1)
        }
        .tabViewStyle(.page)
        .tint(AppTheme.pine)
    }
}
