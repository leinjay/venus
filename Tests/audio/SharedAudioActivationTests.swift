import Foundation
import XCTest

final class SharedAudioActivationTests: XCTestCase {
    func testShareSheetAcceptsAudioAndFileRepresentations() throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let plist = project.appendingPathComponent("VenusTools/Tools/audiov2/iOS/Share/Info.plist")
        let info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? NSDictionary
        )
        let rule = try XCTUnwrap(info.value(forKeyPath: "NSExtension.NSExtensionAttributes.NSExtensionActivationRule") as? String)

        // Foundation evaluates IN {...}, but the iOS share sheet rejects that form.
        XCTAssertNil(rule.range(of: #"\bIN\s*\{"#, options: [.regularExpression, .caseInsensitive]))
        let predicate = NSPredicate(format: rule)
        let examples = [
            "public.mp3": true, "public.mpeg-4-audio": true, "com.apple.m4a-audio": true,
            "public.file-url": true, "public.data": true,
            "public.url": false, "public.plain-text": false, "public.jpeg": false
        ]
        for (identifier, expected) in examples {
            let attachment = ["registeredTypeIdentifiers": [identifier]]
            let input = ["extensionItems": [["attachments": [attachment]]]]
            XCTAssertEqual(predicate.evaluate(with: input), expected, identifier)
        }
    }
}
