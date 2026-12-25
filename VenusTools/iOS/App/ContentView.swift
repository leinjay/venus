import AuthenticationServices
import Combine
import SwiftUI
import UIKit
import WebKit

enum SettingsRoute: Hashable { case models, gpt, aliyun, storage, atlasRouting }

@MainActor
final class AppNavigation: ObservableObject {
    static let atlasTab = 4
    @Published var selectedTab = 0
    @Published var showsAssistant = false
    @Published var recordingPath: [UUID] = []
    @Published private(set) var requestedTaskID: UUID?
    @Published private(set) var requestedMapLink: TaskMapLink?
    private var routePreview: AtlasRoute?
    @Published private(set) var sharedAudioRequestPending = false

    func openTask(_ id: UUID) {
        requestedTaskID = id
        selectedTab = 0
    }

    func consumeTaskRequest() -> UUID? {
        defer { requestedTaskID = nil }
        return requestedTaskID
    }

    func openAtlas(_ link: TaskMapLink, preview: AtlasRoute? = nil) {
        routePreview = preview
        requestedMapLink = link
        selectedTab = Self.atlasTab
    }

    func consumeMapRequest() -> (link: TaskMapLink, preview: AtlasRoute?)? {
        defer { requestedMapLink = nil; routePreview = nil }
        return requestedMapLink.map { ($0, routePreview) }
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
        openSettings(.models, onReturn: onReturn)
    }
    func openAtlasRoutingSettings(onReturn: (() -> Void)? = nil) {
        openSettings(.atlasRouting, onReturn: onReturn)
    }
    private func openSettings(_ route: SettingsRoute, onReturn: (() -> Void)?) {
        if selectedTab != 3 { returnTab = selectedTab; returnAction = onReturn }
        settingsPath = [route]; selectedTab = 3
    }
    func returnFromSettings() {
        let tab = returnTab, action = returnAction
        returnTab = nil; returnAction = nil; settingsPath = []
        if let tab { selectedTab = tab }
        action?()
    }
}

struct ContentView: View {
    @State private var driveAppearance: ColorScheme?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @StateObject private var navigation = AppNavigation()
    @StateObject private var assistant = AssistantSession()
    @StateObject private var reminderStore = TaskStore()
    @StateObject private var recordingStore = RecordingStore()
    @StateObject private var appleAccount = AppleAccountStore()
    @StateObject private var remote = RemoteAccount()
    @StateObject private var atlas = AtlasStore()
    @State private var miniPlayerPosition = UnitPoint(x: 1, y: 0.70)
    @State private var wasInBackground = false

    var body: some View {
        TabView(selection: $navigation.selectedTab) {
            TaskListView(store: reminderStore)
                .overlay { miniPlayer }
                .tabItem { Label("庶务", systemImage: "bell") }
                .tag(0)
            RecordingView(store: recordingStore, tasks: reminderStore)
                .overlay { miniPlayer }
                .tabItem { Label("拾音", systemImage: "waveform") }
                .tag(1)
            PerspectiveView(isSelected: navigation.selectedTab == 2, api: remote.api, owner: remote.owner)
                .id(remote.sessionID)
                .overlay { miniPlayer }
                .tabItem { Label("视角", systemImage: "book.closed") }
                .tag(2)
            AtlasView(isSelected: navigation.selectedTab == AppNavigation.atlasTab, store: atlas, tasks: reminderStore)
                .overlay { if !atlas.isNavigating { miniPlayer } }
                .tabItem { Label("四隅", systemImage: "map") }
                .tag(AppNavigation.atlasTab)
            SettingsView(appleAccount: appleAccount)
                .overlay { miniPlayer }
                .tabItem { Label("设置", systemImage: "gearshape") }
                .tag(3)
        }
        .id(skin)
        .sheet(isPresented: $remote.showLogin) { RemoteLoginView().environmentObject(remote) }
        .environmentObject(remote)
        .onReceive(NotificationCenter.default.publisher(for: .venusLibraryChanged)
            .debounce(for: .seconds(2), scheduler: RunLoop.main)) { _ in remote.localChange() }
        .task(id: scenePhase == .active) {
            if scenePhase == .active {
                await remote.watch(RemoteLibrary(tasks: reminderStore, audio: recordingStore))
            }
        }
        .background(KeyboardOutsideTap().allowsHitTesting(false))
        .sheet(isPresented: $navigation.showsAssistant) {
            AssistantView(session: assistant, tasks: reminderStore, recordings: recordingStore, atlas: atlas)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        .environmentObject(navigation)
        .environment(\.assistantWorkspace, AssistantWorkspace(tasks: reminderStore, recordings: recordingStore, atlas: atlas))
        .onAppear { reminderStore.updateWatchRecordingTargets(recordingStore.watchRecordingTargets) }
        .task(id: scenePhase) {
            if scenePhase == .active { await ModelRegistry.shared.monitorGPTProxy() }
        }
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
        .onChange(of: reminderStore.notificationSummaryRequested, initial: true) { _, requested in
            if requested { navigation.selectedTab = 0 }
        }
        .tint(AppTheme.pine)
        .onPreferenceChange(AtlasDriveAppearance.self) { driveAppearance = $0 }
        .preferredColorScheme(driveAppearance ?? .light)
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
                if current is UITextField || current is UITextView || current is WKWebView { return false }
                view = current.superview
            }
            return true
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
