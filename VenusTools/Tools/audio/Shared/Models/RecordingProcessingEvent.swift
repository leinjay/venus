import Foundation

struct RecordingProcessingEvent: Codable, Identifiable {
    var id = UUID()
    let time: Date
    let message: String
    var elapsed: TimeInterval?
    let isFailure: Bool
}
