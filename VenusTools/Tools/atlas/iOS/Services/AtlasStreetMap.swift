import Combine
import CryptoKit
import Foundation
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
        var keys: [Int] {
            let lat = Int(floor(center.latitude * 200))
            let lon = Int(floor(center.longitude * 200))
            var values = [lat * 100000 + lon]
            for y in (lat-1)...(lat+1) {
                for x in (lon-2)...(lon+2) where y != lat || x != lon { values.append(y * 100000 + x) }
            }
            return values
        }
        var key: String { "\(x)/\(y)/\(shifted)" }
        var center: AtlasCoordinate {
            AtlasCoordinate(CLLocationCoordinate2D(latitude: Double(y) / 800, longitude: Double(x) / 800))
        }
        var origin: MKMapPoint {
            MKMapPoint((shifted ? AtlasGCJ02.offset(center) : center).value)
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
        let sourceCount: Int

        // WebKit caches the features by this key. The first package can arrive
        // while the vehicle is still in the same cell as the initial route.
        var renderKey: String { "\(query.key)/\(sourceCount)" }

        static func routeOnly(_ query: Query) -> Area {
            Area(query: query, origin: query.origin, features: [], sourceCount: 0)
        }
    }

    private var cells: [Int: [[Int]]] = [:]

    private var sources: [URL] = []

    func area(for query: Query, files: [URL]) -> Area? {
        guard !files.isEmpty else { return nil }
        if sources != files { cells.removeAll(); sources = files }
        let center = query.center
        let origin = query.origin
        let scale = MKMetersPerMapPointAtLatitude(center.latitude)
        let keys = query.keys
        if cells.count > 36 { cells = cells.filter { keys.contains($0.key) } }
        let missing = keys.filter { cells[$0] == nil }
        if !missing.isEmpty {
            var loaded: [Int: [[Int]]] = [:]
            for url in files {
                if Task.isCancelled { return nil }
                Self.load(url, keys: missing, into: &loaded)
            }
            for key in missing { cells[key] = loaded[key] ?? [] }
        }
        var seen = Set<Int>()
        var nearby: [(meters: Double, row: [Double])] = []
        for key in keys {
            if Task.isCancelled { return nil }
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
        return Area(query: query, origin: origin, features: items, sourceCount: files.count)
    }

    private static func load(_ url: URL, keys: [Int], into loaded: inout [Int: [[Int]]]) {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        sqlite3_exec(db, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT size,data FROM features WHERE cell=?", -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for key in keys {
            sqlite3_reset(statement)
            sqlite3_bind_int64(statement, 1, Int64(key))
            while sqlite3_step(statement) == SQLITE_ROW {
                loaded[key, default: []] += decode(statement)
            }
        }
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

/// Public downloads contain map data only. No location or account is sent in
/// the request body. An asset name identifies a coarse geographic region.
@MainActor
final class AtlasStreetDownloads: ObservableObject {
    static let shared = AtlasStreetDownloads()
    static let preference = "atlas.city.automaticDownloads"
    private static let version = "atlas-cn-20261224"
    private static let remote = RemoteAPI.base.appendingPathComponent("atlas-maps").appendingPathComponent(version)
    static let license = remote.appendingPathComponent("LICENSE-OSM.txt")
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config)
    }()
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(AtlasStreetDownloads.version, isDirectory: true)
    private var catalog: [Int: Package]?
    private var pending: [String: Task<URL, Error>] = [:]
    private var cooldown: [String: Date] = [:]
    @Published private(set) var busy = false
    @Published private(set) var failure: String?
    @Published private(set) var storage = "暂无离线地图"
    @Published private(set) var hasFiles = false
    @Published private(set) var generation = 0

    private struct Manifest: Decodable {
        let schema: Int
        let files: [Package]
    }
    private struct Package: Decodable {
        let id, bytes: Int
        let sha256: String
        let tiles: [Int]
        var name: String { "area-\(id).sqlite" }
    }

    private func file(_ package: Package?, download: Bool) async throws -> URL {
        let name = package?.name ?? "areas.json"
        let dest = directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) { return dest }
        guard download, !Task.isCancelled else { throw CancellationError() }
        if let task = pending[name] { return try await task.value }
        if let retry = cooldown[name], retry > Date() { throw URLError(.cannotConnectToHost) }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        let remote = Self.remote.appendingPathComponent(name)
        let task = Task<URL, Error> {
            var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 35)
            request.setValue("VenusAtlas/1.0", forHTTPHeaderField: "User-Agent")
            let (tmp, response) = try await Self.session.download(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == remote, remote.scheme == "https" else { throw URLError(.badServerResponse) }
            let length = try tmp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            if let package {
                guard length == package.bytes, length > 0, length <= 256_000_000 else {
                    throw URLError(.cannotDecodeContentData)
                }
                let digest = try await Task.detached(priority: .utility) {
                    let data = try Data(contentsOf: tmp, options: .mappedIfSafe)
                    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }.value
                guard digest == package.sha256 else { throw URLError(.cannotDecodeContentData) }
            } else {
                guard (1...8_000_000).contains(length) else { throw URLError(.dataLengthExceedsMaximum) }
                let index = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: tmp))
                guard index.schema == 1, !index.files.isEmpty else { throw URLError(.cannotParseResponse) }
            }
            try Task.checkCancellation()
            try FileManager.default.moveItem(at: tmp, to: dest)
            return dest
        }
        busy = true
        pending[name] = task
        defer {
            pending[name] = nil
            busy = !pending.isEmpty
            refresh()
        }
        do {
            let result = try await task.value
            cooldown[name] = nil
            return result
        } catch {
            cooldown[name] = Date().addingTimeInterval(60)
            throw error
        }
    }

    func packages(for query: AtlasStreetMap.Query, download: Bool,
                  onPartial: (([URL]) async -> Void)? = nil) async -> [URL] {
        if let bundled = AtlasStreetMap.dataURL { return [bundled] }
        var result: [URL] = []
        var failed = false
        do {
            if catalog == nil {
                let url = try await file(nil, download: download)
                let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
                var entries: [Int: Package] = [:]
                for package in manifest.files {
                    for tile in package.tiles { entries[tile] = package }
                }
                catalog = entries
            }
            var seen = Set<Int>()
            let packages = query.keys.compactMap { cell -> Package? in
                let tile = (cell / 4_000_000) * 10_000 + (cell % 100_000) / 40
                guard let item = catalog?[tile], seen.insert(item.id).inserted else { return nil }
                return item
            }
            // The centre cell comes first. Show it before waiting on a second
            // region at the boundary, even when that second download is slow.
            for item in packages {
                if Task.isCancelled { return [] }
                if download, !result.isEmpty, !FileManager.default.fileExists(atPath: directory.appendingPathComponent(item.name).path) {
                    await onPartial?(result)
                }
                do { result.append(try await file(item, download: download)) }
                catch is CancellationError { continue }
                catch { failed = true }
            }
        } catch is CancellationError { return [] }
        catch { failed = true }
        if !Task.isCancelled {
            failure = failed ? "地图包下载失败，暂用已存数据或系统地图。" : nil
        }
        return result
    }

    func retry() {
        failure = nil
        cooldown.removeAll()
        generation += 1
    }

    func refresh() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let packages = urls.filter { $0.pathExtension == "sqlite" }
        let bytes = packages.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        hasFiles = !packages.isEmpty
        storage = hasFiles ? "\(packages.count) 个区域包 · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) : "暂无离线地图"
    }

    func clear() {
        guard !busy else { return }
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            catalog = nil
            refresh()
            retry()
        } catch { failure = "暂时无法清理离线地图。" }
    }
}
