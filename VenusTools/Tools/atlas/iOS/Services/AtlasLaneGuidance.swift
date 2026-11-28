import Compression
import CoreLocation
import Foundation
import SQLite3

struct AtlasLaneDiagram: Equatable {
    enum Arrow: String {
        case through, left, right, reverse
        case slightLeft = "slight_left", slightRight = "slight_right"
        case sharpLeft = "sharp_left", sharpRight = "sharp_right"
        case mergeLeft = "merge_to_left", mergeRight = "merge_to_right"

        var title: String {
            switch self {
            case .through: "直行"
            case .left: "左转"
            case .right: "右转"
            case .reverse: "掉头"
            case .slightLeft: "向左前方"
            case .slightRight: "向右前方"
            case .sharpLeft: "向左急转"
            case .sharpRight: "向右急转"
            case .mergeLeft: "向左并道"
            case .mergeRight: "向右并道"
            }
        }
    }
    struct Lane: Equatable {
        let arrows: [Arrow]
        let highlighted: Bool
    }
    let lanes: [Lane]
    var carriageway: [AtlasCoordinate] = []
    var hasMarkings: Bool { lanes.contains { !$0.arrows.isEmpty } }
    var description: String {
        var parts = ["前方\(lanes.count)条车道"]
        if hasMarkings {
            parts += lanes.enumerated().map { index, lane in
                let direction = lane.arrows.isEmpty ? "方向未标注" : lane.arrows.map(\.title).joined(separator: "或")
                return "左起第\(index + 1)条\(direction)" + (lane.highlighted ? "，符合本次转向" : "")
            }
        }
        return parts.joined(separator: "。")
    }
}

actor AtlasLaneGuidance {
    static let shared = AtlasLaneGuidance()
    static var dataURL: URL? { Bundle.main.url(forResource: "AtlasLanes", withExtension: "sqlite") }

    struct Query: Equatable {
        let center: AtlasCoordinate
        let incoming: Double
        let outgoing: Double
        let symbol: String

        init?(junction: AtlasGuidance.Junction, datum: AtlasMapDatum?) {
            guard let datum, AtlasGCJ02.isWithinBounds(junction.center) else { return nil }
            func gps(_ point: AtlasCoordinate) -> AtlasCoordinate { datum == .gcj02 ? AtlasGCJ02.unoffset(point) : point }
            let middle = gps(junction.center)
            center = middle
            incoming = Self.bearing(gps(junction.approach), middle)
            outgoing = Self.bearing(middle, gps(junction.departure))
            symbol = junction.symbol
        }

        private static func bearing(_ a: AtlasCoordinate, _ b: AtlasCoordinate) -> Double {
            atan2((b.longitude - a.longitude) * cos(a.latitude * .pi / 180), b.latitude - a.latitude) * 180 / .pi
        }

        var arrow: AtlasLaneDiagram.Arrow? {
            let bend = (outgoing - incoming).remainder(dividingBy: 360)
            switch symbol {
            case "arrow.turn.up.left" where bend < -22: return bend < -125 ? .sharpLeft : .left
            case "arrow.turn.up.right" where bend > 22: return bend > 125 ? .sharpRight : .right
            case "arrow.up.left" where bend < -7: return .slightLeft
            case "arrow.up.right" where bend > 7: return .slightRight
            case "arrow.up" where abs(bend) < 23: return .through
            case "arrow.uturn.down" where abs(bend) > 135: return .reverse
            default: return nil
            }
        }
    }

    private struct Road: Decodable {
        let lat: Double
        let lon: Double
        let heading: Double
        let exits: [Double]
        let count: Int
        let markings: [String]?
        let approach: [[Int]]?
    }

    private let url: URL?
    private var cached: [Int64: [Road]] = [:]

    init(url: URL? = AtlasLaneGuidance.dataURL) { self.url = url }

    func diagram(for query: Query) -> AtlasLaneDiagram? {
        guard let url else { return nil }
        let lat = Int(floor((query.center.latitude + 90) * 100))
        let lon = Int(floor((query.center.longitude + 180) * 100))
        let keys = (-1...1).flatMap { dy in (-1...1).map { dx in Int64((lat + dy) * 36_001 + lon + dx) } }
        let missing = keys.filter { cached[$0] == nil }
        if !missing.isEmpty {
            var db: OpaquePointer?
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
                sqlite3_close(db)
                return nil
            }
            defer { sqlite3_close(db) }
            if cached.count + missing.count > 72 { cached.removeAll(keepingCapacity: true) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT size, data FROM cells WHERE id = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(statement) }
            for key in keys where cached[key] == nil {
                sqlite3_reset(statement)
                sqlite3_bind_int64(statement, 1, key)
                cached[key] = sqlite3_step(statement) == SQLITE_ROW ? Self.readCell(statement) : []
            }
        }

        func difference(_ a: Double, _ b: Double) -> Double { abs((a - b).remainder(dividingBy: 360)) }
        var matches: [(score: Double, diagram: AtlasLaneDiagram)] = []
        for road in keys.flatMap({ cached[$0] ?? [] }) {
            let incoming = difference(road.heading, query.incoming)
            guard incoming < 24, let outgoing = road.exits.map({ difference($0, query.outgoing) }).min(), outgoing < 27 else { continue }
            let separation = query.center.distance(to: AtlasCoordinate(.init(latitude: road.lat, longitude: road.lon)))
            guard separation <= 16, (2...12).contains(road.count) else { continue }
            let marks = road.markings?.count == road.count ? road.markings : nil
            let competingExits = road.exits.filter { difference($0, query.outgoing) < 42 }
            let arrow = competingExits.count == 1 ? query.arrow : nil
            let lanes = (0..<road.count).map { index in
                let arrows = marks?[index].split(separator: ";").compactMap { AtlasLaneDiagram.Arrow(rawValue: String($0)) } ?? []
                return AtlasLaneDiagram.Lane(arrows: arrows, highlighted: arrow.map(arrows.contains) ?? false)
            }
            var diagram = AtlasLaneDiagram(lanes: lanes)
            if separation <= 5, incoming < 10, let approach = road.approach, (3...6).contains(approach.count),
               approach.allSatisfy({ $0.count == 2 && $0.allSatisfy { (-1_500...1_500).contains($0) } }),
               lanes.contains(where: \.highlighted) {
                diagram.carriageway = approach.map { offset in
                    AtlasCoordinate(.init(latitude: road.lat + Double(offset[1]) / 1_000_000,
                                          longitude: road.lon + Double(offset[0]) / 1_000_000))
                }
            }
            matches.append((separation + incoming * 0.20 + outgoing * 0.16, diagram))
        }
        matches.sort { $0.score < $1.score }
        guard let match = matches.first else { return nil }
        // Two equally plausible carriageways with different markings cannot identify this approach.
        let alternatives = matches.dropFirst().prefix { $0.score < match.score + 5 }
        if alternatives.contains(where: { $0.diagram.lanes != match.diagram.lanes }) { return nil }
        if alternatives.contains(where: { $0.diagram.carriageway != match.diagram.carriageway }) {
            return AtlasLaneDiagram(lanes: match.diagram.lanes)
        }
        return match.diagram
    }

    private static func readCell(_ statement: OpaquePointer?) -> [Road] {
        let size = Int(sqlite3_column_int(statement, 0))
        let compressed = Int(sqlite3_column_bytes(statement, 1))
        guard (1...2_000_000).contains(size), compressed > 0, let bytes = sqlite3_column_blob(statement, 1) else { return [] }
        var data = Data(count: size)
        let written = data.withUnsafeMutableBytes { output in
            compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, size,
                                      bytes.assumingMemoryBound(to: UInt8.self), compressed, nil, COMPRESSION_ZLIB)
        }
        guard written == size else { return [] }
        return (try? JSONDecoder().decode([Road].self, from: data)) ?? []
    }
}
