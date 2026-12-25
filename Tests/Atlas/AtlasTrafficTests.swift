import Foundation
import XCTest
@testable import VenusAtlasCore

final class AtlasTrafficTests: XCTestCase {
    func testMatchesResampledRemainingRouteButRejectsWrongRoads() throws {
        let a = CGPoint.zero, b = CGPoint(x: 400, y: 0), c = CGPoint(x: 400, y: 200)
        let route = try XCTUnwrap(AtlasTraffic.Path([a, b, c]))
        let fresh = try XCTUnwrap(AtlasTraffic.Path([CGPoint(x: 6, y: 1), CGPoint(x: 230, y: 1), b, b, c]))
        XCTAssertTrue(route.matches(fresh))
        XCTAssertFalse(route.matches(try XCTUnwrap(AtlasTraffic.Path([c, b, a]))))
        XCTAssertFalse(route.matches(try XCTUnwrap(AtlasTraffic.Path([a, c]))))
        XCTAssertFalse(route.matches(try XCTUnwrap(AtlasTraffic.Path([a, CGPoint(x: 200, y: 25), b, c]))))
        let parallel = [a, b, c].map { CGPoint(x: $0.x, y: $0.y + 12) }
        XCTAssertFalse(route.matches(try XCTUnwrap(AtlasTraffic.Path(parallel))))
        XCTAssertNil(AtlasTraffic.Path([a, a]))
    }

    func testRefreshAnchorsAtRequestPositionWithoutRecoloringPassedMiles() throws {
        let raw: [AtlasTrafficSection] = [.init(status: .clear, distance: 80),
                                          .init(status: .severe, distance: 40),
                                          .init(status: .unknown, distance: 40)]
        let updated = try XCTUnwrap(AtlasTraffic.aligned(raw, length: 500, passed: 300))
        XCTAssertEqual(updated.map(\.distance), [300, 100, 50, 50])
        XCTAssertEqual(updated.map(\.status), [.unknown, .clear, .severe, .unknown])
        XCTAssertTrue(AtlasTraffic.hasSevereTraffic(updated, after: 330))
        XCTAssertFalse(AtlasTraffic.hasSevereTraffic(updated, after: 450))
        XCTAssertNil(AtlasTraffic.aligned(raw, length: 500, passed: 500))
        XCTAssertNil(AtlasTraffic.aligned([.init(status: .unknown, distance: 100)], length: 100, passed: 0))
        XCTAssertNil(AtlasTraffic.aligned([.init(status: .clear, distance: .nan)], length: 100, passed: 0))
    }

    func testDetourMustSaveAMinuteAndFivePercent() {
        XCTAssertNil(AtlasTraffic.savings(current: 200, alternative: 141))
        XCTAssertNil(AtlasTraffic.savings(current: 3600, alternative: 3500))
        XCTAssertEqual(AtlasTraffic.savings(current: 1200, alternative: 1140), 1)
        XCTAssertEqual(AtlasTraffic.savings(current: 3600, alternative: 3400), 3)
        XCTAssertNil(AtlasTraffic.savings(current: 100, alternative: 0))
    }
}
