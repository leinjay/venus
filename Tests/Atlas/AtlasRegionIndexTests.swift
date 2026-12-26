import Foundation
import XCTest
@testable import VenusAtlasCore

final class AtlasRegionIndexTests: XCTestCase {
    private let cell = 684021780
    private let digest = String(repeating: "a", count: 64)

    private func index() throws -> AtlasRegionIndex {
        let data = """
        {"schema":1,"version":"atlas-cn-20261224","files":[
          {"id":106,"bytes":13045760,"sha256":"\(digest)","tiles":[1710544],"parts":[
            {"end":19079824,"id":2060000,"bytes":345600,"sha256":"\(digest)"},
            {"end":19079873,"id":2060001,"bytes":365600,"sha256":"\(digest)"}
          ]}]}
        """
        return try AtlasRegionIndex(data: Data(data.utf8))
    }

    func testNearbyOrderAndLegacyCache() throws {
        let index = try index()
        XCTAssertEqual(AtlasRegionIndex.location(cell), 19079824)
        XCTAssertEqual(AtlasRegionIndex.location(cell + 10), 19079828)
        let keys = [cell + 10, cell, cell + 1, cell + 11]
        XCTAssertEqual(index.packages(cells: keys) { _ in false }.map(\.id), [2060001, 2060000])
        XCTAssertEqual(index.packages(cells: keys) { $0.id == 106 }.map(\.id), [106])
        XCTAssertTrue(index.packages(cells: [0]) { _ in false }.isEmpty)
    }

    func testResumeRequiresExactRangeOrFullRestart() throws {
        let file = AtlasRegionFile(id: 3, bytes: 800, sha256: digest)
        XCTAssertEqual(try file.startingOffset(status: 206, contentRange: "bytes 200-799/800", requested: 200), 200)
        XCTAssertEqual(try file.startingOffset(status: 200, contentRange: nil, requested: 200), 0)
        XCTAssertThrowsError(try file.startingOffset(status: 206, contentRange: "bytes 0-799/800", requested: 200))
        XCTAssertThrowsError(try file.startingOffset(status: 206, contentRange: "bytes 200-899/900", requested: 200))
        XCTAssertThrowsError(try file.startingOffset(status: 404, contentRange: nil, requested: 0))
    }

    func testProgressDoesNotClaimCompletionBeforeVerification() {
        XCTAssertEqual(AtlasDownloadProgress(received: 0, total: 0).fraction, 0)
        XCTAssertEqual(AtlasDownloadProgress(received: 3, total: 4).label, "75%")
        XCTAssertEqual(AtlasDownloadProgress(received: 999, total: 1000).label, "99%")
        XCTAssertEqual(AtlasDownloadProgress(received: 1000, total: 1000).label, "校验中")
    }

    func testShippedIndexCoversReferenceLocation() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VenusTools/Tools/atlas/Resources/AtlasRegions.json")
        let shipped = try AtlasRegionIndex(data: Data(contentsOf: url))
        let first = try XCTUnwrap(shipped.packages(cells: [cell]) { _ in false }.first)
        XCTAssertLessThan(first.bytes, 1_000_000)
        XCTAssertEqual(shipped.packages(cells: [cell]) { $0.id == 106 }.first?.id, 106)
    }
}
