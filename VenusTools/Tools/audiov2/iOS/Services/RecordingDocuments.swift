import Foundation

enum RecordingDocumentFormat: String, CaseIterable, Sendable {
    case pdf
    case word = "docx"

    var title: String { self == .pdf ? "PDF" : "Word" }
}

enum RecordingDocumentLayout {
    static let pageSize = CGSize(width: 595, height: 842)
    static let margin: CGFloat = 52
    static let contentWidth = pageSize.width - 2 * margin

    static func maximumMapHeight(firstPart: RecordingDocumentPart?) -> CGFloat {
        // Leave room for the document title and recording details when the map comes first.
        firstPart == .meeting ? 500 : 580
    }
}

enum RecordingDocumentPart: String, Codable, CaseIterable, Sendable {
    case transcript, analysis, meeting

    var title: String {
        switch self {
        case .transcript: return "转写"
        case .analysis: return "分析"
        case .meeting: return "成果"
        }
    }
}

struct RecordingDocumentSection: Sendable {
    enum Block: Sendable {
        case heading(String)
        case text(String)
        case entry(String, body: String, markdown: Bool = false)
        case mindMap(title: String, tree: MeetingMapTree)
    }

    let part: RecordingDocumentPart
    let cachedAt: Date?
    let previousTranscript: Bool
    let blocks: [Block]

    var cacheDescription: String {
        let cache = cachedAt.map { "缓存于  \($0.formatted(date: .numeric, time: .shortened))" }
        let version = previousTranscript ? "来自上一次转写" : nil
        return [cache, version].compactMap { $0 }.joined(separator: "  ·  ")
    }
}

struct RecordingDocumentSource: Equatable {
    let recording: VoiceRecording
    let analysis: RecordingAnalysisArchive?
    let meeting: MeetingExtraction?

    var cachedParts: Set<RecordingDocumentPart> {
        var parts: Set<RecordingDocumentPart> = []
        if recording.transcriptLines.contains(where: { Self.hasText($0.text) }) ||
            Self.hasText(recording.transcriptForAnalysis) || Self.hasText(recording.transcript) {
            parts.insert(.transcript)
        }
        if cachedAnalysis != nil || Self.hasText(recording.summary) { parts.insert(.analysis) }
        if meeting != nil { parts.insert(.meeting) }
        return parts
    }

    private var cachedAnalysis: RecordingAnalysisArchive? {
        guard let analysis, analysis.messages.contains(where: { $0.role == .assistant && Self.hasText($0.text) }) else { return nil }
        return analysis
    }

    func previousTranscriptParts(in parts: Set<RecordingDocumentPart>) -> Set<RecordingDocumentPart> {
        if recording.qwenTranscriptionPending || recording.hasUntranscribedSupplement { return parts }
        let analysis = parts.contains(.analysis) ? cachedAnalysis : nil
        let meeting = parts.contains(.meeting) ? self.meeting : nil
        guard analysis != nil || meeting != nil else { return [] }
        let context = recording.analysisContext
        var previous: Set<RecordingDocumentPart> = []
        if let analysis, analysis.transcript != context.trimmingCharacters(in: .whitespacesAndNewlines) {
            previous.insert(.analysis)
        }
        if let meeting, meeting.sourceDigest != MeetingExtraction.digest(context) { previous.insert(.meeting) }
        return previous
    }

    func sections(for parts: Set<RecordingDocumentPart>) -> [RecordingDocumentSection] {
        let previous = previousTranscriptParts(in: parts)
        return RecordingDocumentPart.allCases.compactMap { part in
            guard parts.contains(part) else { return nil }
            switch part {
            case .transcript: return transcriptSection(previous: previous.contains(part))
            case .analysis: return analysisSection(previous: previous.contains(part))
            case .meeting: return meetingSection(previous: previous.contains(part))
            }
        }
    }

    private func transcriptSection(previous: Bool) -> RecordingDocumentSection? {
        var blocks = recording.sourceTranscriptLines.compactMap { line -> RecordingDocumentSection.Block? in
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let time = "\(playerTimeText(line.start)) - \(playerTimeText(line.end))"
            let label = [time, line.speakerLabel(name: recording.speakerName)].compactMap { $0 }.joined(separator: "  ·  ")
            return .entry(label, body: text)
        }
        if blocks.isEmpty {
            let source = Self.hasText(recording.transcriptForAnalysis) ? recording.transcriptForAnalysis : recording.transcript
            let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            blocks.append(.text(text))
        }
        return .init(part: .transcript, cachedAt: recording.transcriptionCachedAt, previousTranscript: previous, blocks: blocks)
    }

    private func analysisSection(previous: Bool) -> RecordingDocumentSection? {
        if let analysis = cachedAnalysis {
            let blocks: [RecordingDocumentSection.Block] = analysis.messages.filter { Self.hasText($0.text) }.map {
                .entry($0.role == .assistant ? "分析回复" : "提问", body: $0.text, markdown: true)
            }
            return .init(part: .analysis, cachedAt: analysis.savedAt, previousTranscript: previous, blocks: blocks)
        }
        let summary = recording.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return nil }
        return .init(part: .analysis, cachedAt: nil, previousTranscript: previous,
                     blocks: [.entry("会议摘要", body: summary, markdown: true)])
    }

    private func meetingSection(previous: Bool) -> RecordingDocumentSection? {
        guard let meeting else { return nil }
        var blocks: [RecordingDocumentSection.Block] = []
        let topic = meeting.topic.flatMap { Self.hasText($0) ? $0 : nil }
        if !meeting.steps.isEmpty {
            let tree = MeetingMapTree(steps: meeting.steps, edges: meeting.edges)
            blocks.append(.mindMap(title: topic ?? recording.title, tree: tree))
        }
        blocks.append(.heading("会议要点"))
        if let topic { blocks.append(.text("会议主题  \(topic)")) }
        if meeting.steps.isEmpty { blocks.append(.text("没有明确的会议要点。")) }
        for step in meeting.steps {
            let edge = meeting.edges.first { $0.to == step.id }
            let parent = meeting.steps.first { $0.id == edge?.from }
            let relation = parent.map { "所属议题  \($0.title)" }
            let time = step.atSeconds.map { "时间  \(playerTimeText($0))" }
            let body = [relation, edge?.label, time, step.detail].compactMap { $0 }.filter { !$0.isEmpty }
            blocks.append(.entry(step.title, body: body.joined(separator: "\n")))
        }
        blocks.append(.heading("建议任务"))
        if meeting.suggestions.isEmpty { blocks.append(.text("没有明确的行动项。")) }
        for suggestion in meeting.suggestions {
            let assignee = suggestion.assignee.flatMap { $0.isEmpty ? nil : "负责人  \($0)" }
            let due = suggestion.due.flatMap { $0.isEmpty ? nil : "会议提及的期限  \($0)" }
            let time = suggestion.atSeconds.map { "时间  \(playerTimeText($0))" }
            let body = [suggestion.detail, assignee, due, time].compactMap { $0 }.filter { !$0.isEmpty }
            blocks.append(.entry(suggestion.title, body: body.joined(separator: "\n")))
        }
        return .init(part: .meeting, cachedAt: meeting.savedAt, previousTranscript: previous, blocks: blocks)
    }

    private static func hasText(_ value: String) -> Bool {
        value.contains { !$0.isWhitespace }
    }
}

struct RecordingGeneratedDocument: Codable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let createdAt: Date
    let parts: [RecordingDocumentPart]
    let fileName: String
    var format: RecordingDocumentFormat {
        RecordingDocumentFormat(rawValue: (fileName as NSString).pathExtension.lowercased()) ?? .pdf
    }

    init(title: String, parts: [RecordingDocumentPart], format: RecordingDocumentFormat) {
        id = UUID()
        self.title = title
        self.createdAt = .now
        self.parts = parts
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: createdAt)
        fileName = "\(RecordingExportFile.name(from: title)) - \(stamp).\(format.rawValue)"
    }

    func recordingDescription(recordedAt: Date, duration: TimeInterval) -> String {
        "录制于  \(recordedAt.formatted(date: .numeric, time: .shortened))  ·  时长  \(playerTimeText(duration))"
    }

    var generatedDescription: String { "生成于  \(createdAt.formatted(date: .numeric, time: .shortened))" }
}

enum RecordingDocumentLibrary {
    static func directory(for recordingID: UUID) -> URL {
        RecordingStorage.root.appendingPathComponent("GeneratedDocuments", isDirectory: true)
            .appendingPathComponent(recordingID.uuidString, isDirectory: true)
    }

    static func list(for recordingID: UUID) throws -> [RecordingGeneratedDocument] {
        let files = FileManager.default
        let root = directory(for: recordingID)
        guard files.fileExists(atPath: root.path) else { return [] }
        let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let documents: [RecordingGeneratedDocument] = entries.compactMap { entry in
            guard let data = try? Data(contentsOf: entry.appendingPathComponent("document.json")),
                  let document = try? JSONDecoder().decode(RecordingGeneratedDocument.self, from: data),
                  document.id.uuidString == entry.lastPathComponent,
                  document.fileName == (document.fileName as NSString).lastPathComponent,
                  RecordingDocumentFormat(rawValue: (document.fileName as NSString).pathExtension.lowercased()) != nil,
                  files.fileExists(atPath: url(for: document, recordingID: recordingID).path) else { return nil }
            return document
        }
        return documents.sorted { $0.createdAt > $1.createdAt }
    }

    static func url(for document: RecordingGeneratedDocument, recordingID: UUID) -> URL {
        directory(for: recordingID).appendingPathComponent(document.id.uuidString, isDirectory: true)
            .appendingPathComponent(document.fileName)
    }

    static func prepare(_ document: RecordingGeneratedDocument, recordedAt: Date, duration: TimeInterval,
                        sections: [RecordingDocumentSection], staging: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: staging, withIntermediateDirectories: true,
                                  attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let file = staging.appendingPathComponent(document.fileName)
        switch document.format {
        case .pdf:
            try RecordingDocumentPDF.write(document, recordedAt: recordedAt, duration: duration, sections: sections, to: file)
        case .word:
            try RecordingDocumentWord.write(document, recordedAt: recordedAt, duration: duration, sections: sections, to: file)
        }
        try JSONEncoder().encode(document).write(to: staging.appendingPathComponent("document.json"),
                                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func savePrepared(_ document: RecordingGeneratedDocument, staging: URL, recordingID: UUID) throws {
        let root = directory(for: recordingID)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        try files.moveItem(at: staging, to: root.appendingPathComponent(document.id.uuidString, isDirectory: true))
    }

    static func delete(_ document: RecordingGeneratedDocument, recordingID: UUID) throws {
        try FileManager.default.removeItem(at: url(for: document, recordingID: recordingID).deletingLastPathComponent())
    }
}
