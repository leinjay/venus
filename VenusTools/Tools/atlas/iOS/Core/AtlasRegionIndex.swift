import Foundation

struct AtlasRegionFile: Hashable, Sendable {
    let id: Int
    let bytes: Int
    let sha256: String
    var name: String { "area-\(id).sqlite" }

    /// Accept a full response on a resume only if the previous prefix is discarded.
    func startingOffset(status: Int, contentRange: String?, requested: Int) throws -> Int {
        if status == 200 { return 0 }
        guard status == 206, requested > 0, requested < bytes,
              contentRange == "bytes \(requested)-\(bytes - 1)/\(bytes)" else {
            throw URLError(.badServerResponse)
        }
        return requested
    }
}

struct AtlasRegionIndex: Sendable {
    static let version = "atlas-cn-20261224"

    private struct Part: Decodable, Sendable {
        let end, id, bytes: Int
        let sha256: String
        var file: AtlasRegionFile { AtlasRegionFile(id: id, bytes: bytes, sha256: sha256) }
    }
    private struct Region: Decodable, Sendable {
        let id, bytes: Int
        let sha256: String
        let tiles: [Int]
        let parts: [Part]
        var file: AtlasRegionFile { AtlasRegionFile(id: id, bytes: bytes, sha256: sha256) }
    }
    private struct Catalog: Decodable {
        let version: String
        let schema: Int
        let files: [Region]
    }

    private let regions: [Int: Region]

    init(data: Data) throws {
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        guard catalog.schema == 1, catalog.version == Self.version, !catalog.files.isEmpty else {
            throw URLError(.cannotParseResponse)
        }
        var table = [Int: Region]()
        var ids = Set<Int>()
        for region in catalog.files {
            guard !region.parts.isEmpty, ids.insert(region.id).inserted else { throw URLError(.cannotParseResponse) }
            var previous = -1
            for part in region.parts {
                guard part.end > previous, ids.insert(part.id).inserted, (1...256_000_000).contains(part.bytes),
                      part.sha256.utf8.count == 64 else { throw URLError(.cannotParseResponse) }
                previous = part.end
            }
            for tile in region.tiles {
                guard table.updateValue(region, forKey: tile) == nil else { throw URLError(.cannotParseResponse) }
            }
        }
        regions = table
    }

    /// Same 5 x 5 cell Morton order used by scripts/pack_atlas_nearby.py.
    static func location(_ cell: Int) -> Int {
        let x = cell % 100_000 / 5
        let y = cell / 500_000
        var key = 0
        for n in 0..<13 {
            key |= ((x >> n) & 1) << (2 * n)
            key |= ((y >> n) & 1) << (2 * n + 1)
        }
        return key
    }

    func packages(cells: [Int], cached: (AtlasRegionFile) -> Bool) -> [AtlasRegionFile] {
        var seen = Set<Int>()
        var parents = [Int: Bool]()
        return cells.compactMap { cell -> AtlasRegionFile? in
            let tile = (cell / 4_000_000) * 10_000 + (cell % 100_000) / 40
            guard let region = regions[tile] else { return nil }
            let available = parents[region.id] ?? cached(region.file)
            parents[region.id] = available
            let file: AtlasRegionFile
            if available {
                file = region.file
            } else {
                let key = Self.location(cell)
                guard let part = region.parts.first(where: { key <= $0.end }) else { return nil }
                file = part.file
            }
            guard seen.insert(file.id).inserted else { return nil }
            return file
        }
    }
}

struct AtlasDownloadProgress: Equatable, Sendable {
    let received: Int
    let total: Int
    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
    // Completion includes verification and an atomic move to the offline folder.
    var label: String { fraction >= 1 ? "校验中" : "\(Int(fraction * 100))%" }
}
