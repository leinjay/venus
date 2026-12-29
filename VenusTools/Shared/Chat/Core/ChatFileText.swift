import Foundation
import PDFKit
import UniformTypeIdentifiers

enum ChatFileText {
    static let markdownType = UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
    static let supportedTypes: [UTType] = [.plainText, .commaSeparatedText, .json, .rtf, .pdf, markdownType]

    struct ReadError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func read(_ url: URL, preservingWhitespace: Bool = false) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { localURL in
            result = Result { try extract(localURL, preservingWhitespace: preservingWhitespace) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw ReadError("无法访问所选文件。") }
        return try result.get()
    }

    private static func extract(_ url: URL, preservingWhitespace: Bool) throws -> String {
        let text: String
        switch url.pathExtension.lowercased() {
        case "pdf":
            guard let document = PDFDocument(url: url) else { throw ReadError("无法读取这份 PDF。") }
            guard !document.isLocked else { throw ReadError("请先解锁 PDF 再导入。") }
            text = document.string ?? ""
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReadError("这份 PDF 没有可提取的文字。")
            }
        case "rtf":
            text = try NSAttributedString(url: url, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                          documentAttributes: nil).string
        default:
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            guard let decoded = String(data: data, encoding: utf16 ? .utf16 : .utf8), !decoded.contains("\u{0}") else {
                throw ReadError("无法读取文字，请将文件另存为 UTF-8 或带字节序标记的 UTF-16。")
            }
            text = decoded.hasPrefix("\u{feff}") ? String(decoded.dropFirst()) : decoded
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ReadError("文件中没有可导入的文字。") }
        return preservingWhitespace ? text : trimmed
    }
}
