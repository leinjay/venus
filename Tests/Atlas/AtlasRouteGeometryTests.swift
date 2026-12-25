import CoreGraphics
import XCTest
@testable import VenusAtlasCore

final class AtlasRouteGeometryTests: XCTestCase {
    func testMultiStopCandidatesPreserveOrderAndReuseSharedLegs() {
        let choices = AtlasRouteGeometry.candidates([[1, 2], [3], [4, 5, 6]])
        XCTAssertEqual(choices, [[1, 3, 4], [2, 3, 5], [1, 3, 6]])
        XCTAssertEqual(AtlasRouteGeometry.candidates([[1], [], [2]]), [[1, nil, 2]])
    }

    func testTrafficUsesMileageAndPreservesTinySections() {
        let stops = AtlasRouteGeometry.colorStops([100, 0, 0.2, 299.8])
        XCTAssertEqual(stops.map(\.index), [0, 0, 2, 2, 3, 3])
        XCTAssertEqual(stops.first?.position, 0)
        XCTAssertEqual(stops.last?.position, 1)
        XCTAssertEqual(stops[1].position, 99.5 / 400, accuracy: 0.00001)
        XCTAssertTrue(zip(stops, stops.dropFirst()).allSatisfy { $0.position < $1.position })
        XCTAssertTrue(AtlasRouteGeometry.colorStops([0, -1, .nan]).isEmpty)
    }

    func testChevronSpacingContinuesThroughTurnAndRepeatedPoint() {
        let corner = CGPoint(x: 40, y: 0)
        let marks = AtlasRouteGeometry.chevrons(on: [.zero, corner, corner, CGPoint(x: 40, y: 60)],
                                                visible: CGRect(x: -1, y: -1, width: 100, height: 100))
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks[0][1], CGPoint(x: 25.5, y: 0))
        XCTAssertEqual(marks[1][1], CGPoint(x: 40, y: 29.5))
    }

    func testZoomedPathOnlyDrawsVisibleMarks() {
        let marks = AtlasRouteGeometry.chevrons(on: [.zero, CGPoint(x: 4_400_000, y: 0)],
                                                visible: CGRect(x: 440_000, y: -10, width: 88, height: 20))
        XCTAssertEqual(marks.count, 2)
        XCTAssertEqual(marks.first?[1].x, 440_025.5)
    }

    func testTapUsesSegmentsAndClampsToEndpoints() {
        let line = [CGPoint.zero, .zero, CGPoint(x: 100, y: 0)]
        XCTAssertEqual(AtlasRouteGeometry.distance(from: CGPoint(x: 50, y: 8), to: line), 8)
        XCTAssertEqual(AtlasRouteGeometry.distance(from: CGPoint(x: 103, y: 4), to: line), 5)
    }
}
