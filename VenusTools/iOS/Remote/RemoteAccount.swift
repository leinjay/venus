import Foundation
import Network
import Security
import SwiftUI

extension Notification.Name {
    static let venusLibraryChanged = Notification.Name("venus.remote.libraryChanged")
}

@MainActor
final class RemoteAccount: ObservableObject {
    @Published private(set) var owner: RemoteProfile?
    @Published private(set) var api: RemoteAPI?
    @Published private(set) var status = "仅保存在本机"
    @Published private(set) var syncing = false
    @Published var showLogin = false
    @Published private(set) var sessionID = UUID()
    private(set) var reader: ReaderClient?
    @Published private(set) var conflicts: [URL] = []

    enum AtlasSync { case idle, fetching, ready, retry }
    @Published private(set) var atlasSync = AtlasSync.idle
    private var atlasWork: Task<Void, Never>?
    private var aliyunWork: Task<Void, Never>?
    private var nextAliyunSync = Date.distantPast
    private var nextAtlasSync = Date.distantPast

    private let monitor = NWPathMonitor()
    private var work: Task<Void, Never>?
    private var library: RemoteLibrary?
    private var active = false
    private var connected = false
    private var preferences = SyncedPreference.snapshot()
    private var delayedSync: Task<Void, Never>?
    private var retryCount = 0
    private var dirty = false
    private nonisolated static let binding = RemoteSync.root.appendingPathComponent("owner.json")
    private static let welcome = "venus.remote.welcome"

    init() {
        do {
            owner = try Self.readOwner()
            if owner != nil {
                if let token = try RemoteKeychain.read() {
                    api = RemoteAPI(cookie: token)
                    status = "等待同步"
                } else {
                    status = "登录原账号后继续同步"
                }
            }
        } catch { status = "无法读取账号，数据保留在本机" }
        configureReader()
        showLogin = owner == nil && !UserDefaults.standard.bool(forKey: Self.welcome)
        ModelRegistry.shared.setRemoteSession(api, owner: owner?.accountId)
        AtlasRoutingSettings.boundAccount = owner?.accountId
        refreshAtlasKey()
        refreshAliyunKey()
        refreshConflicts()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.connected != online else { return }
                self.connected = online
                if online {
                    self.sync()
                } else if self.api != nil {
                    self.delayedSync?.cancel()
                    self.status = "离线使用中，联网后自动同步"
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "venus.remote.network"))
    }

    deinit { monitor.cancel() }

    nonisolated static func readOwner() throws -> RemoteProfile? {
        guard FileManager.default.fileExists(atPath: binding.path) else { return nil }
        return try JSONDecoder().decode(RemoteProfile.self, from: Data(contentsOf: binding))
    }

    // Settings and the reading tab must use the same profile, study records and offline cache.
    private func configureReader() {
        reader = nil
        guard let api, let owner else { return }
        let library = PerspectiveStore(api: api, owner: owner)
        guard library.usesGateway else { return }
        reader = ReaderClient(api: api, owner: owner, library: library)
        reader?.account = self
    }

    func closeWelcome() {
        UserDefaults.standard.set(true, forKey: Self.welcome)
        showLogin = false
    }

    private func refreshConflicts() {
        let root = RemoteSync.root.appendingPathComponent("Conflicts", isDirectory: true)
        conflicts = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)) ?? []
    }

    func connect(_ service: RemoteAPI, profile: RemoteProfile) throws {
        if let bound = try Self.readOwner(), bound.accountId != profile.accountId || bound.username != profile.username {
            throw RemoteFailure.wrongOwner
        }
        try FileManager.default.createDirectory(at: RemoteSync.root, withIntermediateDirectories: true)
        try JSONEncoder().encode(profile).write(to: Self.binding, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        owner = profile
        try RemoteKeychain.save(service.cookie)
        api = service
        ModelRegistry.shared.setRemoteSession(service, owner: profile.accountId)
        configureReader()
        sessionID = UUID()
        AtlasRoutingSettings.boundAccount = profile.accountId
        atlasWork?.cancel()
        atlasWork = nil
        refreshAtlasKey(force: true)
        aliyunWork?.cancel()
        aliyunWork = nil
        nextAliyunSync = .distantPast
        refreshAliyunKey()
        closeWelcome()
        sync()
    }

    func signOut(expired: Bool = false) {
        atlasWork?.cancel()
        atlasWork = nil
        aliyunWork?.cancel()
        aliyunWork = nil
        atlasSync = .idle
        delayedSync?.cancel()
        retryCount = 0
        work?.cancel()
        work = nil
        dirty = false
        syncing = false
        let old = api
        if let old, let owner { LegacyReaderCookies.clear(old, owner: owner) }
        api = nil
        ModelRegistry.shared.setRemoteSession(nil, owner: nil)
        configureReader()
        sessionID = UUID()
        status = expired ? "登录已过期，重新登录后继续同步" : "已退出，数据保留在本机"
        do { try RemoteKeychain.remove() }
        catch { status = "无法清除登录凭据，请解锁设备后重试" }
        if let old, !expired { Task { await old.logout() } }
    }

    func setActive(_ value: Bool, library source: RemoteLibrary) {
        library = source
        active = value
        if value { sync() }
        else { delayedSync?.cancel() }
    }

    func preferencesChanged() {
        let snapshot = SyncedPreference.snapshot()
        guard snapshot != preferences else { return }
        preferences = snapshot
        localChange()
    }

    func localChange() {
        guard api != nil else { return }
        dirty = true
        retryCount = 0
        guard active && connected && !syncing else { return }
        // A single save can update the item, its conversation and several files.
        scheduleSync(after: .milliseconds(600))
    }

    private func scheduleSync(after delay: Duration) {
        delayedSync?.cancel()
        delayedSync = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.beginSync()
        }
    }

    private func refreshAliyunKey() {
        guard let api, let owner, aliyunWork == nil, Date() >= nextAliyunSync else { return }
        let id = sessionID
        aliyunWork = Task { [weak self] in
            do {
                let setup = try await api.modelSetup(for: owner)
                guard let self, !Task.isCancelled, sessionID == id else { return }
                try ModelRegistry.shared.installRemoteModels(setup, owner: owner.accountId)
                nextAliyunSync = Date().addingTimeInterval(6 * 3600)
            } catch {
                guard let self, !Task.isCancelled, sessionID == id else { return }
                nextAliyunSync = Date().addingTimeInterval(180)
            }
            self?.aliyunWork = nil
        }
    }

    func refreshAtlasKey(force: Bool = false) {
        guard let api, let owner, atlasWork == nil, force || Date() >= nextAtlasSync else { return }
        let id = sessionID
        atlasSync = .fetching
        atlasWork = Task { [weak self] in
            do {
                let key = try await api.atlasKey(for: owner)
                guard let self, !Task.isCancelled, sessionID == id else { return }
                try AtlasRoutingSettings.setManagedKey(key, owner: owner.accountId)
                nextAtlasSync = Date().addingTimeInterval(6 * 3600)
                atlasSync = .ready
            } catch {
                guard let self, !Task.isCancelled, sessionID == id else { return }
                nextAtlasSync = Date().addingTimeInterval(180)
                atlasSync = .retry
            }
            self?.atlasWork = nil
        }
    }

    func sync() {
        retryCount = 0
        delayedSync?.cancel()
        if syncing { dirty = true; return }
        beginSync()
    }

    private func beginSync() {
        if active && connected {
            refreshAtlasKey()
            refreshAliyunKey()
        }
        guard active, let api, let owner, let library, !syncing else { return }
        guard connected else { status = "离线使用中，联网后自动同步"; return }
        status = "正在同步"
        dirty = false
        syncing = true
        let id = sessionID
        work = Task {
            var needsRetry = false
            defer {
                if sessionID == id {
                    syncing = false
                    work = nil
                    refreshConflicts()
                    if !connected { status = "离线使用中，联网后自动同步" }
                    if dirty { sync() }
                    else if needsRetry && active && connected && retryCount < 4 {
                        scheduleSync(after: .seconds(5 << retryCount))
                        retryCount += 1
                    }
                }
            }
            do {
                let transfer = RemoteTransfer(api: api, owner: owner.accountId)
                let result = try await RemoteSync(library: library, transfer: transfer).run { key in
                    // The defaults notification is delivered on the next run loop.
                    // Don't treat this downloaded change as another local save.
                    preferences[key] = key.value()
                }
                guard sessionID == id else { return }
                needsRetry = result.pending > 0
                status = result.pending == 0
                    ? "已同步 · " + Date().formatted(date: .omitted, time: .shortened)
                    : "\(result.pending) 条记录等待重试"
                if result.conflicts > 0 { status += " · 已保留 \(result.conflicts) 份冲突副本" }
            } catch RemoteFailure.expired {
                if sessionID == id { signOut(expired: true) }
            } catch {
                needsRetry = true
                if sessionID == id { status = "暂时无法同步，已保存在本机" }
            }
        }
    }
}

private enum RemoteKeychain {
    static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Venus") + ".remote",
        kSecAttrAccount as String: RemoteAPI.origin
    ]

    static func read() throws -> String? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw RemoteFailure.unavailable }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ value: String) throws {
        let data = Data(value.utf8)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw RemoteFailure.unavailable }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw RemoteFailure.unavailable }
    }
}
