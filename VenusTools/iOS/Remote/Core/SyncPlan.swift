import Foundation

struct SyncCheckpoint: Codable, Equatable {
    // Version zero marks a first upload that may have reached the server.
    let version: Int
    let fingerprint: String?
}

enum SyncPlan: Equatable {
    case unchanged, publish(base: Int), archiveAndPublish(base: Int), fetch(keepLocalCopy: Bool)

    // A missing local record means deletion only after this installation saw a live version.
    static func decide(previous: SyncCheckpoint?, local: String?, remote: Int?, explicitlyDeleted: Bool = false) -> Self {
        // An object can acquire Manager memory before its first library upload.
        if explicitlyDeleted && local == nil && remote == nil { return .publish(base: 0) }
        guard let remote else {
            return local == nil ? .unchanged : .publish(base: 0)
        }
        if explicitlyDeleted && local == nil { return .publish(base: remote) }
        let changed = local != previous?.fingerprint
        if previous?.version == remote {
            return changed ? .publish(base: remote) : .unchanged
        }
        // Only a known prior state proves there was a local edit. A new device
        // still bootstraps from the server, preserving any pre-existing local data.
        if changed, previous != nil {
            return .archiveAndPublish(base: remote)
        }
        return .fetch(keepLocalCopy: changed || previous?.version == 0)
    }
}

/// Only explicitly saved, non-sensitive settings enter the library. Each has its
/// own checkpoint so a change to the task list cannot overwrite a remote skin.
enum SyncedPreference: String, CaseIterable {
    case skin = "venus.appearance.skin"
    case taskTimeline = "tasks.grid"
    case calendarTimeline = "tasks.calendarTimeline"
    case taskSort = "tasks.sort"
    case explicitSort = "tasks.sortExplicit"
    case highQuality = "recordings.highQuality"
    case city = "atlas.navigation.city"
    case threeD = "atlas.navigation.3d"
    case weather = "atlas.navigation.weatherSkin"
    case festivals = "atlas.navigation.festivals"

    var record: String { "preference/" + rawValue }

    func value(in defaults: UserDefaults = .standard) -> String? {
        guard defaults.object(forKey: rawValue) != nil else { return nil }
        switch self {
        case .skin: return defaults.string(forKey: rawValue)
        case .taskSort: return String(defaults.integer(forKey: rawValue))
        default: return defaults.bool(forKey: rawValue) ? "true" : "false"
        }
    }

    static func snapshot(in defaults: UserDefaults = .standard) -> [Self: String] {
        allCases.reduce(into: [:]) { $0[$1] = $1.value(in: defaults) }
    }

    enum Failure: Error { case invalid }

    func apply(_ value: String?, to defaults: UserDefaults = .standard) throws {
        guard let value else { defaults.removeObject(forKey: rawValue); return }
        switch self {
        case .skin:
            guard ["classic", "sky", "lilac", "sunset", "blossom", "graphite"].contains(value) else { throw Failure.invalid }
            defaults.set(value, forKey: rawValue)
        case .taskSort:
            guard let order = Int(value), (0...2).contains(order) else { throw Failure.invalid }
            defaults.set(order, forKey: rawValue)
        default:
            guard let enabled = Bool(value) else { throw Failure.invalid }
            defaults.set(enabled, forKey: rawValue)
        }
    }
}

// Snapshot tokens prevent a delayed upload from acknowledging a newer deletion.
struct SyncDeletions {
    private static let lock = NSLock()
    private let key: String
    private let defaults: UserDefaults

    init(owner: String, defaults: UserDefaults = .standard) {
        key = "venus.pendingDeletions." + owner
        self.defaults = defaults
    }

    func pending() -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }

    func add(_ record: String) {
        Self.lock.withLock {
            var items = pending()
            items[record] = UUID().uuidString
            defaults.set(items, forKey: key)
        }
    }

    func acknowledge(_ record: String, token: String) {
        Self.lock.withLock {
            var items = pending()
            guard items[record] == token else { return }
            items.removeValue(forKey: record)
            defaults.set(items, forKey: key)
        }
    }
}
