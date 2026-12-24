import Foundation

enum RecordingAnalysisRole: String, Codable, Hashable {
    case user
    case assistant
}

struct RecordingAnalysisMessage: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var role: RecordingAnalysisRole
    var text: String
    var createdAt: Date = .now
    var analysisData: Data?
}

struct RecordingAnalysisArchive: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var recordingID: UUID
    var title: String
    var recordingCreatedAt: Date
    var savedAt: Date = .now
    var duration: TimeInterval
    var transcript: String
    var messages: [RecordingAnalysisMessage]

    var analysisPreview: String {
        messages.last(where: { $0.role == .assistant })?.text ?? "尚无分析回复"
    }
}
