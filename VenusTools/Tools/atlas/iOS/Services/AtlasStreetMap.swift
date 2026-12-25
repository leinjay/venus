import Compression
import MapKit
import SQLite3

/// Offline vector geometry, queried away from the main thread. Positions in
/// the bundle are WGS84. The renderer receives local metres only.
actor AtlasStreetMap {
    static let shared = AtlasStreetMap()
    static let dataURL = Bundle.main.url(forResource: "AtlasCity", withExtension: "sqlite")

    struct Query: Equatable {
        let x: Int
        let y: Int
        let shifted: Bool
        var key: String { "\(x)/\(y)/\(shifted)" }
        var center: AtlasCoordinate {
            AtlasCoordinate(CLLocationCoordinate2D(latitude: Double(y) / 800, longitude: Double(x) / 800))
        }
        init?(coordinate: AtlasCoordinate, datum: AtlasMapDatum?) {
            guard let datum, AtlasGCJ02.isWithinBounds(coordinate) else { return nil }
            shifted = datum == .gcj02
            let p = shifted ? AtlasGCJ02.unoffset(coordinate) : coordinate
            x = Int((p.longitude * 800).rounded())
            y = Int((p.latitude * 800).rounded())
        }
    }

    struct Area {
        let query: Query
        let origin: MKMapPoint
        let features: [[Double]]
    }

    private var cells: [Int: [[Int]]] = [:]

    func area(for query: Query) -> Area? {
        guard let url = Self.dataURL else { return nil }
        let center = query.center
        let origin = MKMapPoint((query.shifted ? AtlasGCJ02.offset(center) : center).value)
        let scale = MKMetersPerMapPointAtLatitude(center.latitude)
        let lat = Int(floor(center.latitude * 200))
        let lon = Int(floor(center.longitude * 200))
        var keys: [Int] = []
        for y in (lat-1)...(lat+1) {
            for x in (lon-2)...(lon+2) { keys.append(y * 100000 + x) }
        }
        if cells.count > 36 { cells = cells.filter { keys.contains($0.key) } }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT size,data FROM features WHERE cell=?", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var seen = Set<Int>()
        var nearby: [(meters: Double, row: [Double])] = []
        for key in keys {
            if Task.isCancelled { return nil }
            if cells[key] == nil {
                sqlite3_reset(statement)
                sqlite3_bind_int64(statement, 1, Int64(key))
                var records: [[Int]] = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    records += Self.decode(statement)
                }
                cells[key] = records
            }
            for row in cells[key] ?? [] {
                guard row.count >= 9, row.count % 2 == 1, seen.insert(row[0]).inserted else { continue }
                var points = row[1...4].map { Double($0) }
                var minX = Double.infinity, minY = Double.infinity
                var maxX = -Double.infinity, maxY = -Double.infinity
                for i in stride(from: 5, to: row.count, by: 2) {
                    let point = AtlasCoordinate(CLLocationCoordinate2D(latitude: Double(row[i+1]) / 1e6, longitude: Double(row[i]) / 1e6))
                    let local = MKMapPoint((query.shifted ? AtlasGCJ02.offset(point) : point).value)
                    let x = (local.x - origin.x) * scale
                    let y = (local.y - origin.y) * scale
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                    points.append((x * 10).rounded() / 10)
                    points.append((y * 10).rounded() / 10)
                }
                let distance = hypot(max(0, minX, -maxX), max(0, minY, -maxY))
                if distance <= 480 { nearby.append((distance, points)) }
            }
        }
        let covered = nearby.contains { $0.meters <= 135 && $0.row.first == 1 }
        let items = covered ? nearby.sorted { $0.meters < $1.meters }.prefix(1200).map { $0.row } : []
        return Area(query: query, origin: origin, features: items)
    }

    private static func decode(_ statement: OpaquePointer?) -> [[Int]] {
        let size = Int(sqlite3_column_int(statement, 0))
        let count = Int(sqlite3_column_bytes(statement, 1))
        guard (1...8_000_000).contains(size), count > 0, let bytes = sqlite3_column_blob(statement, 1) else { return [] }
        var data = Data(count: size)
        let written = data.withUnsafeMutableBytes { buffer in
            compression_decode_buffer(buffer.bindMemory(to: UInt8.self).baseAddress!, size,
                bytes.assumingMemoryBound(to: UInt8.self), count, nil, COMPRESSION_ZLIB)
        }
        guard written == size else { return [] }
        return (try? JSONDecoder().decode([[Int]].self, from: data)) ?? []
    }
}
