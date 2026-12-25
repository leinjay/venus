import Foundation

struct SyncCheckpoint: Codable, Equatable {
    let version: Int
    let fingerprint: String?
}

enum SyncPlan: Equatable {
    case unchanged, publish(base: Int), fetch(keepLocalCopy: Bool)

    // A missing local record means deletion only after this installation saw a live version.
    static func decide(previous: SyncCheckpoint?, local: String?, remote: Int?) -> Self {
        guard let remote else {
            return local == nil ? .unchanged : .publish(base: 0)
        }
        let changed = local != previous?.fingerprint
        if previous?.version == remote {
            return changed ? .publish(base: remote) : .unchanged
        }
        if changed && local == nil && previous?.fingerprint != nil {
            return .publish(base: remote)
        }
        return .fetch(keepLocalCopy: changed)
    }
}
