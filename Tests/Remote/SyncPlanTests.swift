import XCTest
@testable import VenusSyncCore

final class SyncPlanTests: XCTestCase {
    func testBootstrapAndOfflineChanges() {
        let old = SyncCheckpoint(version: 3, fingerprint: "a")
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: "a", remote: nil), .publish(base: 0))
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: nil, remote: 3), .fetch(keepLocalCopy: false))
        XCTAssertEqual(SyncPlan.decide(previous: old, local: "a", remote: 3), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: old, local: "b", remote: 3), .publish(base: 3))
        XCTAssertEqual(SyncPlan.decide(previous: old, local: "a", remote: 4), .fetch(keepLocalCopy: false))
        XCTAssertEqual(SyncPlan.decide(previous: old, local: "b", remote: 4), .fetch(keepLocalCopy: true))
    }

    func testDeletionDoesNotResurrectAfterRetry() {
        let old = SyncCheckpoint(version: 3, fingerprint: "a")
        XCTAssertEqual(SyncPlan.decide(previous: old, local: nil, remote: 3), .publish(base: 3))
        XCTAssertEqual(SyncPlan.decide(previous: old, local: nil, remote: 4), .publish(base: 4))
        let deleted = SyncCheckpoint(version: 4, fingerprint: nil)
        XCTAssertEqual(SyncPlan.decide(previous: deleted, local: nil, remote: 4), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: deleted, local: nil, remote: 5), .fetch(keepLocalCopy: false))
    }
}
