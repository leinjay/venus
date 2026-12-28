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
        XCTAssertEqual(SyncPlan.decide(previous: old, local: "b", remote: 4), .archiveAndPublish(base: 4))
    }

    func testDeletionQueueUsesAccountRecordAndAcknowledgementToken() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let a = SyncDeletions(owner: "A", defaults: defaults)
        let b = SyncDeletions(owner: "B", defaults: defaults)
        a.add("task/1")
        a.add("audio/1")
        let token = try XCTUnwrap(a.pending()["task/1"])
        a.add("task/1")
        a.acknowledge("task/1", token: token)
        XCTAssertEqual(a.pending().count, 2)
        XCTAssertTrue(b.pending().isEmpty)
        a.acknowledge("task/1", token: try XCTUnwrap(a.pending()["task/1"]))
        XCTAssertEqual(Array(a.pending().keys), ["audio/1"])
    }

    func testExplicitDeletionBeforeFirstSync() {
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: nil, remote: nil), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: nil, remote: nil, explicitlyDeleted: true), .publish(base: 0))
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: "restored", remote: nil, explicitlyDeleted: true), .publish(base: 0))
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: nil, remote: 2, explicitlyDeleted: true), .publish(base: 2))
        XCTAssertEqual(SyncPlan.decide(previous: SyncCheckpoint(version: 1, fingerprint: "old"),
                                       local: nil, remote: 3, explicitlyDeleted: true), .publish(base: 3))
        let first = SyncCheckpoint(version: 0, fingerprint: nil)
        XCTAssertEqual(SyncPlan.decide(previous: first, local: nil, remote: nil, explicitlyDeleted: true), .publish(base: 0))
    }

    func testDeletionDoesNotResurrectAfterRetry() {
        let old = SyncCheckpoint(version: 3, fingerprint: "a")
        XCTAssertEqual(SyncPlan.decide(previous: old, local: nil, remote: 3), .publish(base: 3))
        XCTAssertEqual(SyncPlan.decide(previous: old, local: nil, remote: 4), .archiveAndPublish(base: 4))
        let deleted = SyncCheckpoint(version: 4, fingerprint: nil)
        XCTAssertEqual(SyncPlan.decide(previous: deleted, local: nil, remote: 4), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: deleted, local: nil, remote: 5), .fetch(keepLocalCopy: false))
    }

    func testOfflineOperationsConvergeToSavedState() {
        let saved = SyncCheckpoint(version: 2, fingerprint: "original")
        XCTAssertEqual(SyncPlan.decide(previous: saved, local: "edited twice", remote: 2), .publish(base: 2))
        XCTAssertEqual(SyncPlan.decide(previous: saved, local: "original", remote: 2), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: nil, remote: nil), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: nil, local: "pre-existing", remote: 2), .fetch(keepLocalCopy: true))
        XCTAssertEqual(SyncPlan.decide(previous: saved, local: "offline", remote: 5), .archiveAndPublish(base: 5))
        let sent = SyncCheckpoint(version: 6, fingerprint: "offline")
        XCTAssertEqual(SyncPlan.decide(previous: sent, local: "offline", remote: 6), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: sent, local: nil, remote: 6), .publish(base: 6))
    }

    func testFirstUploadLosesReplyThenDeviceGoesOffline() {
        let pending = SyncCheckpoint(version: 0, fingerprint: "created")
        XCTAssertEqual(SyncPlan.decide(previous: pending, local: "created", remote: nil), .publish(base: 0))
        XCTAssertEqual(SyncPlan.decide(previous: pending, local: nil, remote: nil), .unchanged)
        XCTAssertEqual(SyncPlan.decide(previous: pending, local: nil, remote: 1), .archiveAndPublish(base: 1))
        XCTAssertEqual(SyncPlan.decide(previous: pending, local: "updated", remote: 1), .archiveAndPublish(base: 1))
        XCTAssertEqual(SyncPlan.decide(previous: pending, local: "created", remote: 1), .fetch(keepLocalCopy: true))
    }

    func testOnlySavedPreferencesAreTransferredAndValidated() throws {
        let name = "VenusSyncTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("private", forKey: "unrelated")
        XCTAssertTrue(SyncedPreference.snapshot(in: defaults).isEmpty)
        try SyncedPreference.skin.apply("sky", to: defaults)
        try SyncedPreference.taskSort.apply("2", to: defaults)
        try SyncedPreference.highQuality.apply("false", to: defaults)
        XCTAssertThrowsError(try SyncedPreference.skin.apply("bad", to: defaults))
        XCTAssertThrowsError(try SyncedPreference.taskSort.apply("-1", to: defaults))
        XCTAssertThrowsError(try SyncedPreference.highQuality.apply("maybe", to: defaults))
        XCTAssertEqual(SyncedPreference.snapshot(in: defaults), [.skin: "sky", .taskSort: "2", .highQuality: "false"])
        try SyncedPreference.skin.apply(nil, to: defaults)
        XCTAssertNil(SyncedPreference.skin.value(in: defaults))
        XCTAssertEqual(defaults.string(forKey: "unrelated"), "private")
    }
}
