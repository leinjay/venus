import XCTest
@testable import VenusSyncCore

final class MCPLinkTests: XCTestCase {
    func testOnlyExactVenusLinks() {
        let origin = "https://login.example"
        let id = String(repeating: "aZ_1-7ht", count: 4)
        let web = origin + "/oauth2/mcp/authorize?request=" + id
        let app = "venustools-mcp://authorize/" + id
        XCTAssertEqual(MCPLink(web, origin: origin)?.id, id)
        XCTAssertEqual(MCPLink(app, origin: origin)?.id, id)
        for url in [web + "&request=2", web + "#", web.replacingOccurrences(of: origin, with: origin + ".other"),
                    app + "/", app + "?redirect=elsewhere", String(app.dropLast()), app.replacingOccurrences(of: "_", with: "%")] {
            XCTAssertNil(MCPLink(url, origin: origin))
        }
    }

    func testListAndCode() throws {
        let list = try MCPAccessReply.decode(Data(#"{"grants":[{"id":"x","name":"Demo","created":1000,"expires":9000}]}"#.utf8))
        XCTAssertEqual(list.grants?.first?.expires.timeIntervalSince1970, 9)
        let request = try MCPAccessReply.decode(Data(#"{"name":"Demo","code":"012345","expires":9000}"#.utf8))
        XCTAssertEqual(request.code, "012345")
        XCTAssertNil(request.grants)
    }
}
