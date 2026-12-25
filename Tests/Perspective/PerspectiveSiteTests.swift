import Foundation
import XCTest
@testable import VenusPerspectiveCore

final class PerspectiveSiteTests: XCTestCase {
    private let site = PerspectiveSite(origin: URL(string: "https://venus.example")!)

    func testGatewayPagesUseOneOrigin() {
        XCTAssertEqual(site.home.absoluteString, "https://venus.example/venus_perspective/")
        for hash in ["today", "today/saved", "english", "english/words", "books", "resource", "feedback"] {
            XCTAssertEqual(site.destination(URL(string: site.home.absoluteString + "#/" + hash)!), .page)
        }
        for path in ["/venus_perspective/account/", "/overview/accounts/", "/venus_perspective/media/lesson.mp3"] {
            XCTAssertEqual(site.destination(URL(string: "https://venus.example:443" + path)!), .page)
        }
        for path in ["/oauth2/authorize?state=abc", "/oauth2/start", "/oauth2/login/abc"] {
            XCTAssertEqual(site.destination(URL(string: "https://venus.example" + path)!), .authentication)
        }
    }

    func testExternalLinksAndLessonFrames() {
        for url in ["https://venus.example.other/venus_perspective/", "https://other.example/oauth2/start",
                    "https://venus.example:8443/venus_perspective/", "https://venus.example/venus_perspective_extra"] {
            XCTAssertEqual(site.destination(URL(string: url)!), .external)
            XCTAssertFalse(site.allowsEmbed(URL(string: url)!))
        }
        for url in ["http://venus.example/venus_perspective/", "https://user@venus.example/venus_perspective/",
                    "file:///tmp/a", "javascript:void(0)", "data:text/plain,Hello"] {
            XCTAssertEqual(site.destination(URL(string: url)!), .blocked)
        }
        XCTAssertTrue(site.allowsEmbed(URL(string: "https://www.youtube-nocookie.com/embed/id")!))
        XCTAssertFalse(site.allowsEmbed(URL(string: "https://player.vimeo.com.other/embed/id")!))
        XCTAssertFalse(site.allowsEmbed(URL(string: "https://player.vimeo.com:1234/embed/id")!))
    }

    func testOnlyPublicReadingIdentifiersCanIndexTheCache() {
        func id(_ hash: String) -> String? {
            PerspectiveSite.readingID(URL(string: site.home.absoluteString + "#" + hash)!)
        }
        XCTAssertEqual(id("/read/abc_1-a?from=%2Ftoday"), "abc_1-a")
        XCTAssertEqual(id("/read/a"), "a")
        for hash in ["/english/words", "/resource/read/a", "/books/a", "/read/../a", "/read/",
                     "/read/a/b", "/read/a%2Fb", "/read/" + String(repeating: "a", count: 65)] {
            XCTAssertNil(id(hash))
        }
    }

    func testOfflineCopyKeepsPoetryAndRejectsOversizeBodies() {
        func reading(_ body: String) -> PerspectiveReading {
            PerspectiveReading(id: "poem", title: "山居秋暝", source: "王维", section: "诗歌", body: body, link: nil)
        }
        let poem = reading("空山新雨后，\n天气晚来秋。")
        XCTAssertTrue(poem.isValid)
        XCTAssertEqual(poem.card.kind, .poem)
        XCTAssertEqual(poem.card.metadata, "王维")
        XCTAssertFalse(reading("").isValid)
        XCTAssertFalse(reading(String(repeating: "字", count: 350_000)).isValid)
    }
}
