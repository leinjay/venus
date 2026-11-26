#if canImport(Darwin)
import XCTest
@testable import VenusModelCore

private final class StalledModelProtocol: URLProtocol, @unchecked Sendable {
    static let started = Notification.Name("ModelRequestCancellationTests.started")

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        if url.lastPathComponent == "body" {
            let headers = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                          headerFields: ["Content-Type": "text/event-stream"])!
            client?.urlProtocol(self, didReceive: headers, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(repeating: 0x41, count: 16_384))
        }
        NotificationCenter.default.post(name: Self.started, object: url)
        // Leave the request open until its data task is cancelled.
    }

    override func stopLoading() {}
}

final class ModelRequestCancellationTests: XCTestCase {
    private var configuration: URLSessionConfiguration {
        let settings = URLSessionConfiguration.ephemeral
        settings.protocolClasses = [StalledModelProtocol.self]
        return settings
    }

    func testAlreadyCancelledRequestNeverStartsReading() async {
        let request = URLRequest(url: URL(string: "https://test.invalid/cancelled")!)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ModelWire.readResponse(for: request, configuration: configuration, delegate: nil) { _, _ in
                XCTFail("A pre-cancelled request should never reach the response reader")
                return ""
            }
        }
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testCancelsWhileWaitingForHeaders() async { await checkStalledRequest(waitForBody: false) }
    func testCancelsWhileReadingBody() async { await checkStalledRequest(waitForBody: true) }

    private func checkStalledRequest(waitForBody: Bool) async {
        let url = URL(string: "https://test.invalid/" + (waitForBody ? "body" : "headers"))!
        let stalled = expectation(description: "Reached the part of the request that will stall")
        let cancelled = expectation(description: "Request finished with cancellation")
        let observer = NotificationCenter.default.addObserver(forName: StalledModelProtocol.started, object: nil, queue: nil) { note in
            if !waitForBody, note.object as? URL == url { stalled.fulfill() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let task = Task {
            defer { cancelled.fulfill() }
            do {
                _ = try await ModelWire.readResponse(for: URLRequest(url: url), configuration: configuration, delegate: nil) { bytes, _ in
                    var iterator = bytes.makeAsyncIterator()
                    _ = try await iterator.next()
                    stalled.fulfill()
                    while try await iterator.next() != nil {}
                    try Task.checkCancellation()
                    return ""
                }
                XCTFail("Expected cancellation")
            } catch {
                XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled, "\(error)")
            }
        }
        await fulfillment(of: [stalled], timeout: 3)
        task.cancel()
        await fulfillment(of: [cancelled], timeout: 3)
    }
}
#endif
