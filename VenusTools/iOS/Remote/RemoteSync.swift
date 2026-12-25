import Foundation

@MainActor
struct RemoteSync {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("VenusRemote", isDirectory: true)
    let library: RemoteLibrary
    let transfer: RemoteTransfer

    struct Result {
        var conflicts = 0
        var pending = 0
    }

    func run() async throws -> Result {
        let url = Self.root.appendingPathComponent("checkpoints.json")
        let fm = FileManager.default
        var checkpoints = fm.fileExists(atPath: url.path)
            ? try JSONDecoder().decode([String: SyncCheckpoint].self, from: Data(contentsOf: url)) : [:]
        guard let versions = try await transfer.call(.init(op: "index")).versions else { throw RemoteFailure.invalid }
        let names = try library.keys().union(versions.keys).union(checkpoints.keys)
        var result = Result()
        // Prioritize small changes over original audio. Each completed record survives cancellation.
        let ordered = names.sorted {
            if $0.hasPrefix("audio/") != $1.hasPrefix("audio/") { return $1.hasPrefix("audio/") }
            return $0 < $1
        }
        for name in ordered {
            try Task.checkCancellation()
            do {
                let key = try RemoteKey(name)
                let local = try library.read(key)
                let fingerprint = local?.fingerprint
                let plan = SyncPlan.decide(previous: checkpoints[name], local: fingerprint, remote: versions[name])
                let next: SyncCheckpoint
                switch plan {
                case .unchanged:
                    continue
                case .publish(let base):
                    let version = try await transfer.publish(local, key: name, base: base)
                    // A newer edit made during upload must still differ from this snapshot next time.
                    next = SyncCheckpoint(version: version, fingerprint: fingerprint)
                case .fetch(let keep):
                    let response = try await transfer.call(.init(op: "get", id: name))
                    guard let version = response.version, let parts = response.parts else { throw RemoteFailure.invalid }
                    var data: Data?
                    if let first = parts.first { data = try await transfer.metadata(first) }
                    let change = try library.prepare(key, data: data)
                    guard change.files.count == max(0, parts.count - 1) else { throw RemoteFailure.invalid }
                    for (hashes, target) in zip(parts.dropFirst(), change.files) {
                        try await transfer.restore(hashes, to: target)
                    }
                    try Task.checkCancellation()
                    guard try library.read(key)?.fingerprint == fingerprint else { throw RemoteFailure.changed }
                    if data != local?.data {
                        if keep, let local {
                            try archive(local, name: name)
                            result.conflicts += 1
                        }
                        try change.commit()
                    }
                    next = SyncCheckpoint(version: version, fingerprint: try library.read(key)?.fingerprint)
                }
                checkpoints[name] = next
                try JSONEncoder().encode(checkpoints).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
