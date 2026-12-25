import Foundation

struct AtlasTrafficSection: Codable, Equatable {
    enum Status: String, Codable { case unknown, clear, slow, congested, severe }
    let status: Status
    var distance: Double
}

enum AtlasTraffic {
    static let interval: TimeInterval = 60
    static let lifetime: TimeInterval = 120

    // Coordinates are in a shared local metric projection. Compare in travel order,
    // including every bend in either polyline, even on long sparse segments.
    struct Path {
        private let points: [CGPoint]
        private let distances: [Double]
        let length: Double

        init?(_ input: [CGPoint]) {
            var kept: [CGPoint] = []
            var cumulative: [Double] = []
            var total = 0.0
            for p in input {
                guard p.x.isFinite, p.y.isFinite else { return nil }
                if let q = kept.last {
                    let d = hypot(p.x - q.x, p.y - q.y)
                    if d < 0.01 { continue }
                    total += d
                }
                kept.append(p)
                cumulative.append(total)
            }
            guard total > 0, total.isFinite else { return nil }
            points = kept
            distances = cumulative
            length = total
        }

        func matches(_ other: Path) -> Bool {
            guard abs(length - other.length) <= max(20, length * 0.015) else { return false }
            return follows(other) && other.follows(self)
        }

        private func follows(_ other: Path) -> Bool {
            var j = 1
            for i in points.indices {
                let at = distances[i] / length * other.length
                while j + 1 < other.points.count && other.distances[j] < at { j += 1 }
                let a = other.points[j - 1], b = other.points[j]
                let t = (at - other.distances[j - 1]) / (other.distances[j] - other.distances[j - 1])
                let dx = b.x - a.x, dy = b.y - a.y
                let x = points[i].x - a.x - t * dx
                let y = points[i].y - a.y - t * dy
                // Allow modest along-road snapping, reject displaced parallel roads.
                if hypot(x, y) > 20 || abs(x * dy - y * dx) > 9 * hypot(dx, dy) { return false }
            }
            return true
        }
    }

    // Keep a full-leg mileage axis. The old prefix has no new traffic observations.
    static func aligned(_ sections: [AtlasTrafficSection], length: Double, passed: Double) -> [AtlasTrafficSection]? {
        guard length.isFinite, passed >= 0, passed < length,
              sections.allSatisfy({ $0.distance.isFinite && $0.distance > 0 }),
              sections.contains(where: { $0.status != .unknown }) else { return nil }
        let total = sections.reduce(0.0) { $0 + $1.distance }
        guard total.isFinite, total > 0 else { return nil }
        var result: [AtlasTrafficSection] = passed > 0 ? [.init(status: .unknown, distance: passed)] : []
        for s in sections {
            result.append(.init(status: s.status, distance: s.distance / total * (length - passed)))
        }
        return result
    }

    static func hasSevereTraffic(_ sections: [AtlasTrafficSection], after passed: Double) -> Bool {
        var offset = 0.0
        for s in sections {
            offset += s.distance
            if s.status == .severe && offset > passed { return true }
        }
        return false
    }

    static func savings(current: TimeInterval, alternative: TimeInterval) -> Int? {
        let delta = current - alternative
        guard alternative > 0, current.isFinite, delta >= max(60, current * 0.05),
              delta < 31_536_000 else { return nil }
        return Int(delta / 60)
    }
}
