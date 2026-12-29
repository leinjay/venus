import Foundation

// A scene can be cleared offline. Flush the account's pending clear before
// fetching that scene's context, even if a library sync is already in progress.
@MainActor
enum SceneClears {
    private static var inFlight: [String: Task<Void, Error>] = [:]

    static func enqueue(_ key: String, owner: String, api: RemoteAPI?) {
        SyncDeletions(owner: "scene." + owner).add(key)
        NotificationCenter.default.post(name: .venusLibraryChanged, object: nil)
        if let api {
            Task { try? await flush(key, owner: owner, api: api) }
        }
    }

    static func flushAll(owner: String, api: RemoteAPI) async throws {
        let queue = SyncDeletions(owner: "scene." + owner)
        for key in queue.pending().keys {
            try Task.checkCancellation()
            try await flush(key, owner: owner, api: api)
        }
    }

    static func flush(_ key: String, owner: String, api: RemoteAPI) async throws {
        let queue = SyncDeletions(owner: "scene." + owner)
        let index = owner + "/" + key
        while let token = queue.pending()[key] {
            if let existing = inFlight[index] {
                try await existing.value
                continue
            }
            let parts = key.split(separator: "/", maxSplits: 1)
            guard parts.count == 2 else { throw RemoteFailure.invalid }
            let work = Task {
                defer { inFlight[index] = nil }
                _ = try await api.memory("clear", ["scene": String(parts[0]), "id": String(parts[1])])
                queue.acknowledge(key, token: token)
            }
            inFlight[index] = work
            try await work.value
        }
    }
}

@MainActor
struct RemoteSync {
    nonisolated static let root = URL.applicationSupportDirectory.appendingPathComponent("VenusRemote", isDirectory: true)
    let library: RemoteLibrary
    let transfer: RemoteTransfer

    // Keep a deletion until a successful sync, even if no checkpoint ever existed.
    // Only identifiers go into the queue. The library remains bound when signed out.
    nonisolated static func rememberDeletion(_ key: String) {
        guard let owner = try? RemoteAccount.readOwner() else { return }
        SyncDeletions(owner: owner.accountId).add(key)
    }

    struct Result {
        var conflicts = 0
        var pending = 0
    }

    func run(onPreferenceApplied: (SyncedPreference) -> Void) async throws -> Result {
        try await SceneClears.flushAll(owner: transfer.owner, api: transfer.api)
        let url = Self.root.appendingPathComponent("checkpoints.json")
        let fm = FileManager.default
        var checkpoints = fm.fileExists(atPath: url.path)
            ? try JSONDecoder().decode([String: SyncCheckpoint].self, from: Data(contentsOf: url)) : [:]
        func save(_ checkpoint: SyncCheckpoint?, for name: String) throws {
            checkpoints[name] = checkpoint
            try JSONEncoder().encode(checkpoints).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let index = try await transfer.call(.init(op: "index", preferences: true))
        let conversationTransfer = RemoteTransfer(api: transfer.api, owner: transfer.owner, conversation: true)
        let conversationIndex = try await conversationTransfer.call(.init(op: "index"))
        guard var versions = index.versions, let conversationVersions = conversationIndex.versions,
              !versions.keys.contains(where: { $0.hasPrefix("chat/") || $0.hasPrefix("daily/") }),
              conversationVersions.keys.allSatisfy({ $0.hasPrefix("chat/") || $0.hasPrefix("daily/") })
        else { throw RemoteFailure.invalid }
        versions.merge(conversationVersions) { _, new in new }
        let queue = SyncDeletions(owner: transfer.owner)
        let deleted = queue.pending()
        func acknowledge(_ name: String) {
            if let token = deleted[name] { queue.acknowledge(name, token: token) }
        }
        let names = try library.keys().union(versions.keys).union(checkpoints.keys).union(deleted.keys).filter {
            index.preferences == true || !$0.hasPrefix("preference/")
        }
        var result = Result()
        // Prioritize small changes over original audio. Each completed record survives cancellation.
        let ordered = names.sorted {
            if (deleted[$0] != nil) != (deleted[$1] != nil) { return deleted[$0] != nil }
            if $0.hasPrefix("audio/") != $1.hasPrefix("audio/") { return $1.hasPrefix("audio/") }
            return $0 < $1
        }
        for name in ordered {
            try Task.checkCancellation()
            do {
                let selected = (name.hasPrefix("chat/") || name.hasPrefix("daily/")) ? conversationTransfer : transfer
                let key = try RemoteKey(name)
                let local = try library.read(key)
                let fingerprint = local?.fingerprint
                let plan = SyncPlan.decide(previous: checkpoints[name], local: fingerprint, remote: versions[name],
                                           explicitlyDeleted: deleted[name] != nil)
                let next: SyncCheckpoint
                switch plan {
                case .unchanged:
                    if checkpoints[name]?.version == 0 && versions[name] == nil { try save(nil, for: name) }
                    acknowledge(name)
                    continue
                case .publish(let base):
                    // If the first PUT succeeds but its reply is lost, a deletion
                    // before reconnect must not redownload that new record.
                    if checkpoints[name] == nil {
                        try save(SyncCheckpoint(version: 0, fingerprint: fingerprint), for: name)
                    }
                    let version = try await selected.publish(local, key: name, base: base, resetMemory: deleted[name] != nil)
                    // A newer edit made during upload must still differ from this snapshot next time.
                    next = SyncCheckpoint(version: version, fingerprint: fingerprint)
                case .archiveAndPublish(let base):
                    // Save the exact remote revision before replacing it. Never
                    // install those files over the user's current attachments.
                    let response = try await selected.call(.init(op: "get", id: name))
                    guard response.version == base, let parts = response.parts else { throw RemoteFailure.changed }
                    var data: Data?
                    if let first = parts.first { data = try await selected.metadata(first) }
                    if data != local?.data {
                        if let data {
                            try await archiveRemote(data, attachments: parts.dropFirst(), key: key, name: name, version: base, transfer: selected)
                            result.conflicts += 1
                        }
                        try Task.checkCancellation()
                        guard try library.read(key)?.fingerprint == fingerprint else { throw RemoteFailure.changed }
                        let version = try await selected.publish(local, key: name, base: base, resetMemory: deleted[name] != nil)
                        next = SyncCheckpoint(version: version, fingerprint: fingerprint)
                    } else {
                        next = SyncCheckpoint(version: base, fingerprint: fingerprint)
                    }
                case .fetch(let keep):
                    let response = try await selected.call(.init(op: "get", id: name))
                    guard let version = response.version, let parts = response.parts else { throw RemoteFailure.invalid }
                    var data: Data?
                    if let first = parts.first { data = try await selected.metadata(first) }
                    let change = try library.prepare(key, data: data)
                    guard change.files.count == max(0, parts.count - 1) else { throw RemoteFailure.invalid }
                    for (hashes, target) in zip(parts.dropFirst(), change.files) {
                        try await selected.restore(hashes, to: target)
                    }
                    try Task.checkCancellation()
                    guard try library.read(key)?.fingerprint == fingerprint else { throw RemoteFailure.changed }
                    if data != local?.data {
                        if keep, let local {
                            try archive(local, name: name)
                            result.conflicts += 1
                        }
                        try change.commit()
                        if case .preference(let preference) = key { onPreferenceApplied(preference) }
                    }
                    next = SyncCheckpoint(version: version, fingerprint: try library.read(key)?.fingerprint)
                }
                try save(next, for: name)
                acknowledge(name)
            } catch RemoteFailure.expired {
                throw RemoteFailure.expired
            } catch is URLError {
                throw RemoteFailure.unavailable
            } catch RemoteFailure.unavailable {
                throw RemoteFailure.unavailable
            } catch {
                try Task.checkCancellation()
                result.pending += 1
            }
            await Task.yield()
        }
        return result
    }

    private func archiveRemote(_ data: Data, attachments: ArraySlice<[String]>, key: RemoteKey,
                               name: String, version: Int, transfer: RemoteTransfer) async throws {
        let files = try library.prepare(key, data: data).files
        guard files.count == attachments.count else { throw RemoteFailure.invalid }
        let folder = Self.root.appendingPathComponent("Conflicts", isDirectory: true)
            .appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + "-remote-\(version)")
        let fm = FileManager.default
        if fm.fileExists(atPath: folder.appendingPathComponent("record.json").path) { return }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (hashes, file) in zip(attachments, files) {
            try await transfer.restore(hashes, to: folder.appendingPathComponent(file.lastPathComponent))
        }
        try data.write(to: folder.appendingPathComponent("record.json"),
                       options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func archive(_ record: RemoteRecord, name: String) throws {
        let folder = Self.root.appendingPathComponent("Conflicts", isDirectory: true)
            .appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + "-" + UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try record.data.write(to: folder.appendingPathComponent("record.json"),
                              options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        for file in Set(record.files) {
            try fm.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent))
        }
    }
}
