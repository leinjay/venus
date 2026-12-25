import CoreGraphics
import Foundation

enum AtlasRouteGeometry {
    // Combine the same provider rank across stops, with no additional requests.
    // Keep missing legs in incomplete plans so their stop indices are preserved.
    static func candidates<Leg>(_ options: [[Leg]]) -> [[Leg?]] {
        let count = max(1, options.map(\.count).max() ?? 0)
        return (0..<count).map { rank in
            options.map { $0.indices.contains(rank) ? $0[rank] : $0.first }
        }
    }

    // Distances are measured along the path, not by vertex count. Keep color changes
    // within a metre even when a long straight road has only two vertices.
    static func colorStops(_ distances: [Double]) -> [(index: Int, position: CGFloat)] {
        let indices = distances.indices.filter { distances[$0].isFinite && distances[$0] > 0 }
        let total = indices.reduce(0.0) { $0 + distances[$1] }
        guard total.isFinite, total > 0 else { return [] }
        var stops: [(Int, CGFloat)] = []
        var offset = 0.0
        for index in indices {
            let inset = min(0.5, distances[index] / 4)
            let start = index == indices.first ? 0 : (offset + inset) / total
            offset += distances[index]
            let end = index == indices.last ? 1 : (offset - inset) / total
            stops.append((index, CGFloat(start)))
            stops.append((index, CGFloat(end)))
        }
        return stops
    }

    static func distance(from point: CGPoint, to points: [CGPoint]) -> CGFloat {
        var nearest = CGFloat.infinity
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            let lengthSquared = dx * dx + dy * dy
            guard lengthSquared > 0 else { continue }
            let t = min(1, max(0, ((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared))
            nearest = min(nearest, hypot(point.x - (a.x + t * dx), point.y - (a.y + t * dy)))
        }
        return nearest
    }

    // Work in screen points so the marks keep the same weight at each zoom.
    static func chevrons(on points: [CGPoint], visible: CGRect) -> [[CGPoint]] {
        let spacing: CGFloat = 44
        var result: [[CGPoint]] = []
        var next: CGFloat = 24
        for (a, b) in zip(points, points.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            guard length.isFinite, length > 0 else { continue }
            let x = (b.x - a.x) / length, y = (b.y - a.y) / length
            // Jump over offscreen mileage instead of stepping across a country at street zoom.
            let projection = (visible.midX - a.x) * x + (visible.midY - a.y) * y
            let radius = hypot(visible.width, visible.height) / 2
            var position = next + max(0, ceil((projection - radius - next) / spacing)) * spacing
            while position <= min(length, projection + radius) && result.count < 256 {
                let center = CGPoint(x: a.x + x * position, y: a.y + y * position)
                if visible.contains(center) {
                    let tail = CGPoint(x: center.x - 1.7 * x, y: center.y - 1.7 * y)
                    result.append([CGPoint(x: tail.x + 3.4 * y, y: tail.y - 3.4 * x),
                                   CGPoint(x: center.x + 1.5 * x, y: center.y + 1.5 * y),
                                   CGPoint(x: tail.x - 3.4 * y, y: tail.y + 3.4 * x)])
                }
                position += spacing
            }
            if length >= next { next += (floor((length - next) / spacing) + 1) * spacing }
            next -= length
        }
        return result
    }
}
