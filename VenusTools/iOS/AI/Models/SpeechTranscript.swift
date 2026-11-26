import Foundation

struct TimestampedSpeechSegment: Codable, Sendable {
    let start: TimeInterval
    let duration: TimeInterval
    let text: String
}

struct TimestampedSpeechTranscript: Codable, Sendable {
    let text: String
    let segments: [TimestampedSpeechSegment]
}
