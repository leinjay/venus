import AuthenticationServices
import Combine
import SwiftUI
import UIKit
import WebKit

enum SettingsRoute: Hashable { case models, gpt, aliyun, storage, atlasRouting, installations }

@MainActor
final class AppNavigation: ObservableObject {
    @Published var selectedTab: AppTab = .tasks
    @Published var recordingPath: [UUID] = []
    @Published private(set) var requestedTaskID: UUID?
    @Published private(set) var requestedMapLink: TaskMapLink?
    private var routePreview: AtlasRoute?
    @Published private(set) var sharedAudioRequestPending = false

    func openTask(_ id: UUID) {
        requestedTaskID = id
        selectedTab = .tasks
    }

    func consumeTaskRequest() -> UUID? {
        defer { requestedTaskID = nil }
        return requestedTaskID
    }

    func openAtlas(_ link: TaskMapLink, preview: AtlasRoute? = nil) {
        routePreview = preview
        requestedMapLink = link
        selectedTab = .atlas
    }

    func consumeMapRequest() -> (link: TaskMapLink, preview: AtlasRoute?)? {
        defer { requestedMapLink = nil; routePreview = nil }
        return requestedMapLink.map { ($0, routePreview) }
    }

    func showSharedRecordings() {
        recordingPath = []
        sharedAudioRequestPending = true
        selectedTab = .recordings
    }

    func openRecording(_ id: UUID) {
        sharedAudioRequestPending = false
        recordingPath = [id]
        selectedTab = .recordings
    }

    func consumeSharedAudioRequest() {
        sharedAudioRequestPending = false
    }

    enum SettingsPage: String, Identifiable {
        case home, models, atlasRouting
        var id: Self { self }
    }

    @Published var settings: SettingsPage?
    private var returnAction: (() -> Void)?

    func openModels(onReturn: (() -> Void)? = nil) {
        returnAction = onReturn
        settings = .models
    }

    func openAtlasRoutingSettings(onReturn: (() -> Void)? = nil) {
        returnAction = onReturn
        settings = .atlasRouting
    }

    func settingsDismissed() {
        let action = returnAction
        returnAction = nil
        action?()
    }
}

struct ContentView: View {
    @State private var driveAppearance: ColorScheme?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @StateObject private var navigation = AppNavigation()
    @StateObject private var reminderStore = TaskStore()
    @StateObject private var recordingStore = RecordingStore()
    @StateObject private var appleAccount = AppleAccountStore()
    @StateObject private var remote = RemoteAccount()
    @StateObject private var installations = InstallationCenter()
    @StateObject private var atlas = AtlasStore()
    @State private var miniPlayerPosition = UnitPoint(x: 1, y: 0.70)
    @State private var wasInBackground = false

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            TaskListView(store: reminderStore)
                .overlay { miniPlayer }
                .tabItem { AppTab.tasks.label }.tag(AppTab.tasks)
            RecordingView(store: recordingStore, tasks: reminderStore)
                .overlay { miniPlayer }
                .tabItem { AppTab.recordings.label }.tag(AppTab.recordings)
            AssistantHome(tasks: reminderStore, recordings: recordingStore, atlas: atlas)
                .overlay { miniPlayer }
                .tabItem { AppTab.assistant.label }.tag(AppTab.assistant)
            PerspectiveView(isSelected: navigation.selectedTab == .perspective, account: remote)
                .id(remote.sessionID)
                .overlay { miniPlayer }
                .tabItem { AppTab.perspective.label }.tag(AppTab.perspective)
            AtlasView(isSelected: navigation.selectedTab == .atlas, store: atlas, tasks: reminderStore)
                .overlay { if !atlas.isNavigating { miniPlayer } }
                .tabItem { AppTab.atlas.label }.tag(AppTab.atlas)
        }
        .onChange(of: skin, initial: true) { _, value in AppTheme.apply(value) }
        .sheet(item: $navigation.settings, onDismiss: navigation.settingsDismissed) { page in
            SettingsView(page: page)
                .fullScreenCover(isPresented: $remote.showLogin) { RemoteLoginView(appleAccount: appleAccount) }
        }
        .fullScreenCover(isPresented: Binding(
            get: { remote.showLogin && navigation.settings == nil },
            set: { remote.showLogin = $0 }
        )) { RemoteLoginView(appleAccount: appleAccount) }
        .modifier(MCPLinkHandler(account: remote))
        .environmentObject(remote)
        .environmentObject(installations)
        .task(id: remote.sessionID) {
            await installations.observe(account: remote, tasks: reminderStore)
        }
        .task(id: remote.sessionID) {
            if let reader = remote.reader { try? await reader.loadProfile() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .venusLibraryChanged)
            .receive(on: RunLoop.main)) { _ in remote.localChange() }
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main)) { _ in remote.preferencesChanged() }
        .onChange(of: scenePhase == .active, initial: true) { _, active in
            remote.setActive(active, library: RemoteLibrary(tasks: reminderStore, audio: recordingStore))
            if active { installations.checkActivation(tasks: reminderStore) }
        }
        .background(KeyboardOutsideTap().allowsHitTesting(false))
        .environmentObject(navigation)
        .environment(\.assistantWorkspace, AssistantWorkspace(tasks: reminderStore, recordings: recordingStore, atlas: atlas))
        .onAppear { reminderStore.updateWatchRecordingTargets(recordingStore.watchRecordingTargets) }
        .task(id: scenePhase) {
            if scenePhase == .active { await appleAccount.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ASAuthorizationAppleIDProvider.credentialRevokedNotification)) { _ in
            Task { await appleAccount.refresh() }
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .background {
                wasInBackground = true
                atlas.enterBackground()
            }
            guard phase == .active else { return }
            // The system Now Playing panel foregrounds the app without a recording URL.
            if wasInBackground, reminderStore.notificationTaskID == nil, !reminderStore.notificationSummaryRequested,
               !navigation.sharedAudioRequestPending, let id = recordingStore.nowPlayingRecordingID {
                navigation.openRecording(id)
            }
            wasInBackground = false
            Task {
                if await recordingStore.importSharedAudio() {
                    navigation.showSharedRecordings()
                }
            }
        }
        .onChange(of: recordingStore.watchRecordingTargets) { _, targets in reminderStore.updateWatchRecordingTargets(targets) }
        .onChange(of: reminderStore.notificationTaskID) { _, id in if id != nil { navigation.selectedTab = .tasks } }
        .onChange(of: reminderStore.notificationSummaryRequested, initial: true) { _, requested in
            if requested { navigation.selectedTab = .tasks }
        }
        .tint(AppTheme.pine)
        .onPreferenceChange(AtlasDriveAppearance.self) { driveAppearance = $0 }
        .preferredColorScheme(driveAppearance ?? .light)
    }

    @ViewBuilder private var miniPlayer: some View {
        if let id = recordingStore.floatingPlaybackRecordingID, let item = recordingStore.recording(id),
           navigation.selectedTab != .recordings || navigation.recordingPath.last != id {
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
                if current is UITextField || current is UITextView || current is WKWebView { return false }
                view = current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
