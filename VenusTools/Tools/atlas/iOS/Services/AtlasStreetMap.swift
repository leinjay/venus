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

/// Range requests use immutable file IDs. Only a verified, atomically moved
/// SQLite file can enter the renderer. An interrupted prefix is never opened.
private enum AtlasRegionTransfer {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpMaximumConnectionsPerHost = 3
        config.timeoutIntervalForResource = 180
        return URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }()

    static func fetch(_ item: AtlasRegionFile, remote: URL, dest: URL,
                      progress: @escaping @MainActor @Sendable (Int) -> Void) async throws -> URL {
        let temp = dest.appendingPathExtension("part")
        for attempt in 0...1 {
            try Task.checkCancellation()
            do {
                let existing = (try? temp.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                let offset = existing > item.bytes ? 0 : existing
                await progress(offset)
                if offset < item.bytes {
                    var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
                    request.setValue("VenusAtlas/2.0", forHTTPHeaderField: "User-Agent")
                    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                    if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
                    let (bytes, response) = try await session.bytes(for: request)
                    guard let http = response as? HTTPURLResponse, http.url == remote, remote.scheme == "https" else {
                        throw URLError(.badServerResponse)
                    }
                    var received = try item.startingOffset(status: http.statusCode,
                        contentRange: http.value(forHTTPHeaderField: "Content-Range"), requested: offset)
                    if received == 0 {
                        try Data().write(to: temp)
                        if offset != 0 { await progress(0) }
                    }
                    let file = try FileHandle(forWritingTo: temp)
                    defer { try? file.close() }
                    try file.seek(toOffset: UInt64(received))
                    var buffer = Data()
                    for try await byte in bytes {
                        guard received < item.bytes else { throw URLError(.cannotDecodeContentData) }
                        buffer.append(byte)
                        received += 1
                        if buffer.count >= 32 * 1024 || received == item.bytes {
                            try Task.checkCancellation()
                            try file.write(contentsOf: buffer)
                            buffer.removeAll(keepingCapacity: true)
                            await progress(received)
                        }
                    }
                    guard received == item.bytes else { throw URLError(.networkConnectionLost) }
                }
                let data = try Data(contentsOf: temp, options: .mappedIfSafe)
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard data.count == item.bytes, digest == item.sha256 else { throw URLError(.cannotDecodeContentData) }
                try Task.checkCancellation()
                try FileManager.default.moveItem(at: temp, to: dest)
                return dest
            } catch let error as URLError {
                if error.code == .cannotDecodeContentData || error.code == .badServerResponse {
                    try? FileManager.default.removeItem(at: temp)
                    await progress(0)
                }
                guard attempt == 0, error.code != .cancelled else { throw error }
                try await Task.sleep(for: .seconds(1))
            }
        }
        throw URLError(.cannotLoadFromNetwork)
    }
}

@MainActor
final class AtlasStreetDownloads: ObservableObject {
    static let shared = AtlasStreetDownloads()
    static let preference = "atlas.city.automaticDownloads"
    private static let remote = RemoteAPI.base.appendingPathComponent("atlas-maps")
        .appendingPathComponent(AtlasRegionIndex.version)
    static let license = remote.appendingPathComponent("LICENSE-OSM.txt")
    private let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent(AtlasRegionIndex.version, isDirectory: true)
    private let index = Task.detached(priority: .utility) {
        guard let url = Bundle.main.url(forResource: "AtlasRegions", withExtension: "json") else {
            throw URLError(.fileDoesNotExist)
        }
        return try AtlasRegionIndex(data: Data(contentsOf: url))
    }
    private var pending: [Int: Task<URL, Error>] = [:]
    private var cooldown: [Int: Date] = [:]
    private var activeQueries = 0
    @Published private var transfers: [Int: AtlasDownloadProgress] = [:]
    @Published private(set) var failure: String?
    @Published private(set) var storage = "暂无离线地图"
    @Published private(set) var hasFiles = false
    @Published private(set) var generation = 0

    var busy: Bool { !transfers.isEmpty }
    var progress: AtlasDownloadProgress {
        AtlasDownloadProgress(received: transfers.values.reduce(0) { $0 + $1.received },
                              total: transfers.values.reduce(0) { $0 + $1.total })
    }

    private func cached(_ item: AtlasRegionFile) -> Bool {
        let url = directory.appendingPathComponent(item.name)
        return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == item.bytes
    }

    private func file(_ item: AtlasRegionFile) async throws -> URL {
        let dest = directory.appendingPathComponent(item.name)
        if cached(item) { return dest }
        if let task = pending[item.id] { return try await task.value }
        if let retry = cooldown[item.id], retry > Date() { throw URLError(.cannotConnectToHost) }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try folder.setResourceValues(flags)
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        let remote = Self.remote.appendingPathComponent(item.name)
        // A moving GPS fix cancels the view's task, not this shared transfer.
        let task = Task<URL, Error> {
            try await AtlasRegionTransfer.fetch(item, remote: remote, dest: dest) { [weak self] count in
                self?.transfers[item.id] = AtlasDownloadProgress(received: count, total: item.bytes)
            }
        }
        pending[item.id] = task
        defer { pending[item.id] = nil }
        do {
            let result = try await task.value
            cooldown[item.id] = nil
            return result
        } catch {
            cooldown[item.id] = Date().addingTimeInterval(30)
            throw error
        }
    }

    func packages(for query: AtlasStreetMap.Query, download: Bool,
                  onPartial: (([URL]) async -> Void)? = nil) async -> [URL] {
        if let bundled = AtlasStreetMap.dataURL { return [bundled] }
        let catalog: AtlasRegionIndex
        do { catalog = try await index.value }
        catch { failure = "地图索引不可用，请更新应用。"; return [] }
        guard !Task.isCancelled else { return [] }
        let packages = catalog.packages(cells: query.keys, cached: cached)
        var result: [URL] = []
        var missing: [AtlasRegionFile] = []
        for item in packages {
            if cached(item) { result.append(directory.appendingPathComponent(item.name)) }
            else { missing.append(item) }
        }
        guard download, !missing.isEmpty else {
            if download { failure = nil }
            return result
        }
        failure = nil
        activeQueries += 1
        defer {
            activeQueries -= 1
            if activeQueries == 0 {
                transfers.removeAll()
                refresh()
            }
        }
        for item in missing where transfers[item.id] == nil {
            transfers[item.id] = AtlasDownloadProgress(received: 0, total: item.bytes)
        }
        var message: String?
        for item in missing {
            if Task.isCancelled { return [] }
            if !result.isEmpty { await onPartial?(result) }
            if Task.isCancelled { return [] }
            do { result.append(try await file(item)) }
            catch is CancellationError { return [] }
            catch {
                if let e = error as? URLError, e.code == .cannotDecodeContentData {
                    message = "地图包校验失败，请重新下载。"
                } else {
                    message = "地图下载中断，可重试续传。\(error.localizedDescription)"
                }
                transfers[item.id] = nil
            }
        }
        if !Task.isCancelled { failure = message }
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
        hasFiles = !packages.isEmpty || urls.contains { $0.pathExtension == "part" }
        storage = !packages.isEmpty ? "\(packages.count) 个区域包 · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) : (hasFiles ? "待续传" : "暂无离线地图")
    }

    func clear() {
        guard !busy else { return }
        do {
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            refresh()
            retry()
        } catch { failure = "暂时无法清理离线地图。" }
    }
}
