import Foundation

struct RecordingTranscriptLine: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var start: TimeInterval
    var end: TimeInterval
    var speakerID: Int?
    var text: String
    var candidateSpeakerIDs: [Int]? = nil
    var simultaneousSpeakerIDs: [Int]? = nil

    func speakerLabel(name: (Int) -> String) -> String? {
        if let speakers = simultaneousSpeakerIDs, speakers.count >= 2 {
            return speakers.map(name).joined(separator: "、") + " 同时讲话"
        }
        if let candidates = candidateSpeakerIDs, candidates.count >= 2 {
            return "可能是 " + candidates.prefix(2).map(name).joined(separator: " / ")
        }
        return speakerID.map(name)
    }
}

struct RecordingAlignmentWord: Sendable {
    let text: String
    let start: TimeInterval
    let end: TimeInterval

    // The aligner omits punctuation and spaces. Map its words back to slices of
    // the original transcript so playback labels never rewrite the transcript.
    static func restoringText(_ text: String, from words: [Self], duration: TimeInterval) -> [Self]? {
        var remaining = text.startIndex
        var starts: [String.Index] = []
        let isSpoken: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "'" }
        var previousStart: TimeInterval = 0
        for word in words {
            guard word.start.isFinite, word.end.isFinite, word.start >= previousStart,
                  word.end >= word.start, word.end <= duration + 0.16 else { return nil }
            previousStart = word.start
            let spoken = word.text.filter(isSpoken)
            guard !spoken.isEmpty else { return nil }
            for (index, character) in spoken.enumerated() {
                while remaining < text.endIndex, !isSpoken(text[remaining]) {
                    text.formIndex(after: &remaining)
                }
                guard remaining < text.endIndex, text[remaining] == character else { return nil }
                if index == 0 { starts.append(remaining) }
                text.formIndex(after: &remaining)
            }
        }
        guard !starts.isEmpty, !text[remaining...].contains(where: isSpoken),
              words.contains(where: { $0.end > $0.start }) else { return nil }
        starts[0] = text.startIndex
        return words.enumerated().map { index, word in
            let end = index + 1 < starts.count ? starts[index + 1] : text.endIndex
            return Self(text: String(text[starts[index]..<end]),
                        start: min(duration, word.start), end: min(duration, word.end))
        }
    }
}
