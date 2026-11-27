import SwiftUI
import UIKit

enum SettingsRoute: Hashable { case models, gpt, storage }

@MainActor
final class AppNavigation: ObservableObject {
    @Published var selectedTab = 0
    @Published var recordingPath: [UUID] = []
    @Published private(set) var requestedTaskID: UUID?
    @Published private(set) var sharedAudioRequestPending = false

    func openTask(_ id: UUID) {
        requestedTaskID = id
        selectedTab = 0
    }

    func consumeTaskRequest() -> UUID? {
        defer { requestedTaskID = nil }
        return requestedTaskID
    }
    func showSharedRecordings() {
        recordingPath = []
        sharedAudioRequestPending = true
        selectedTab = 1
    }

    func openRecording(_ id: UUID) {
        sharedAudioRequestPending = false
        recordingPath = [id]
        selectedTab = 1
    }

    func consumeSharedAudioRequest() {
        sharedAudioRequestPending = false
    }

    @Published var settingsPath: [SettingsRoute] = []
    @Published private(set) var returnTab: Int?
    private var returnAction: (() -> Void)?
    func openModels(onReturn: (() -> Void)? = nil) {
        if selectedTab != 3 { returnTab = selectedTab; returnAction = onReturn }
        settingsPath = [.models]; selectedTab = 3
    }
    func returnFromSettings() {
        let tab = returnTab, action = returnAction
        returnTab = nil; returnAction = nil; settingsPath = []
        if let tab { selectedTab = tab }
        action?()
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @StateObject private var navigation = AppNavigation()
    @StateObject private var reminderStore = TaskStore()
    @StateObject private var recordingStore = RecordingStore()
    @State private var miniPlayerPosition = UnitPoint(x: 1, y: 0.70)
    @State private var wasInBackground = false

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            TaskListView(store: reminderStore)
                .overlay { miniPlayer }
                .tabItem { Label("任务", systemImage: "bell") }
                .tag(0)
            RecordingView(store: recordingStore, tasks: reminderStore)
                .overlay { miniPlayer }
                .tabItem { Label("录音", systemImage: "waveform") }
                .tag(1)
            SettingsView()
                .overlay { miniPlayer }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .id(skin)
        .background(KeyboardOutsideTap().allowsHitTesting(false))
        .environmentObject(navigation)
        .onAppear { reminderStore.updateWatchRecordingTargets(recordingStore.watchRecordingTargets) }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background { wasInBackground = true }
            guard phase == .active else { return }
            // The system Now Playing panel foregrounds the app without a recording URL.
            if wasInBackground, reminderStore.notificationTaskID == nil,
               !navigation.sharedAudioRequestPending, let id = recordingStore.nowPlayingRecordingID {
                navigation.openRecording(id)
            }
            wasInBackground = false
            ModelRegistry.shared.refreshModelDay()
            Task {
                if await recordingStore.importSharedAudio() {
                    navigation.showSharedRecordings()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            ModelRegistry.shared.refreshModelDay()
        }
        .onChange(of: recordingStore.watchRecordingTargets) { _, targets in reminderStore.updateWatchRecordingTargets(targets) }
        .onChange(of: reminderStore.notificationTaskID) { _, id in if id != nil { navigation.selectedTab = 0 } }
        .tint(AppTheme.pine)
        .preferredColorScheme(.light)
    }

    @ViewBuilder private var miniPlayer: some View {
        if let id = recordingStore.floatingPlaybackRecordingID, let item = recordingStore.recording(id),
           navigation.selectedTab != 1 || navigation.recordingPath.last != id {
            RecordingMiniPlayer(title: item.title, isPlaying: recordingStore.playbackIsPlaying,
                                position: $miniPlayerPosition,
                                open: { navigation.openRecording(id) },
                                toggle: { recordingStore.togglePlayback(item) })
                .id(id)
        }
    }
}

// A window observer also covers navigation destinations and presented sheets.
private struct KeyboardOutsideTap: UIViewRepresentable {
    func makeUIView(context: Context) -> Observer { Observer() }
    func updateUIView(_ uiView: Observer, context: Context) {}
    static func dismantleUIView(_ uiView: Observer, coordinator: ()) { uiView.detach() }

    final class Observer: UIView, UIGestureRecognizerDelegate {
        private lazy var tap: UITapGestureRecognizer = {
            let value = UITapGestureRecognizer(target: self, action: #selector(dismissKeyboard))
            value.cancelsTouchesInView = false
            value.delaysTouchesEnded = false
            value.delegate = self
            return value
        }()
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            window?.addGestureRecognizer(tap)
        }
        func detach() { tap.view?.removeGestureRecognizer(tap) }
        @objc private func dismissKeyboard() { window?.endEditing(true) }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let current = view {
                if current is UITextField || current is UITextView { return false }
                view = current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
