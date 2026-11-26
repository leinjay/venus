import Foundation

extension VoiceRecording {
    func playbackDate(at position: TimeInterval) -> Date {
        let totalDuration = duration.isFinite ? max(0, duration) : 0
        let time = position.isFinite ? min(max(0, position), totalDuration) : 0
        let supplementDuration = supplementalSegments.reduce(0) { $0 + max(0, $1.duration) }
        let originalDuration = max(0, totalDuration - supplementDuration)
        guard !supplementalSegments.isEmpty, time >= originalDuration else {
            return createdAt.addingTimeInterval(time)
        }

        var remaining = time - originalDuration
        for segment in supplementalSegments {
            let length = max(0, segment.duration)
            if remaining < length { return segment.createdAt.addingTimeInterval(remaining) }
            remaining -= length
        }

        guard let lastSegment = supplementalSegments.last else { return createdAt }
        return lastSegment.createdAt.addingTimeInterval(max(0, lastSegment.duration))
    }

    var sourceTranscriptLines: [RecordingTranscriptLine] {
        if !transcriptLines.isEmpty { return transcriptLines }
        var lines: [RecordingTranscriptLine] = []
        if let speakerTranscript {
            for rawLine in speakerTranscript.components(separatedBy: .newlines) {
                guard rawLine.first == "[", let close = rawLine.firstIndex(of: "]") else { continue }
                let time = rawLine[rawLine.index(after: rawLine.startIndex)..<close]
                let parts = time.split(separator: ":", omittingEmptySubsequences: false)
                let values = parts.compactMap { Double($0) }
                guard (2...3).contains(parts.count), parts.count == values.count,
                      values.allSatisfy({ $0.isFinite && $0 >= 0 }), values[0] < 1_000_000 else { continue }
                let start = values.reduce(0) { $0 * 60 + $1 }
                guard let milliseconds = UInt64(exactly: (start * 1000).rounded(.towardZero)),
                      milliseconds <= 0xffff_ffff_ffff,
                      let lineID = UUID(uuidString: String(format: "00000000-0000-0000-%04X-%012llX", UInt32(lines.count & 0xffff), milliseconds)) else { continue }

                let content = rawLine[rawLine.index(after: close)...].trimmingCharacters(in: .whitespaces)
                guard let separator = content.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
                let label = content[..<separator].trimmingCharacters(in: .whitespaces)
                let text = content[content.index(after: separator)...].trimmingCharacters(in: .whitespaces)
                let speakerID = speakerProfiles.first(where: { $0.label == label })?.id
                    ?? (label.hasPrefix("说话人 ") ? Int(label.dropFirst("说话人 ".count)).flatMap { $0 > 0 ? $0 - 1 : nil } : nil)
                lines.append(RecordingTranscriptLine(id: lineID, start: start, end: start + 2, speakerID: speakerID, text: text))
            }
        }
        if lines.isEmpty {
            guard !transcript.isEmpty else { return [] }
            let end = duration.isFinite ? max(0, duration) : 0
            return [RecordingTranscriptLine(id: id, start: 0, end: end, speakerID: nil, text: transcript)]
        }
        for index in lines.indices.dropLast() {
            lines[index].end = max(lines[index].start + 0.2, lines[index + 1].start)
        }
        return lines
    }
}

enum RecordingSentences {
    static func split(_ text: String) -> [String] {
        var sentences: [String] = []
        var buffer = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            buffer.append(character)
            let decimalPoint = character == "." && index > 0 && index + 1 < characters.count
                && characters[index - 1].isNumber && characters[index + 1].isNumber
            let ending = "。！？!?；;\n".contains(character) || (character == "." && !decimalPoint)
            let clause = buffer.count >= 35 && "，,、：:".contains(character)
            if ending || clause || buffer.count >= 80 {
                let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { sentences.append(value) }
                buffer = ""
            }
        }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty { sentences.append(value) }
        return sentences
    }

    // Models without word timestamps use estimates within each recognized audio window.
    static func lines(_ line: RecordingTranscriptLine) -> [RecordingTranscriptLine] {
        let sentences = split(line.text)
        guard sentences.count > 1 else { return [line] }
        let total = Double(max(1, sentences.reduce(0) { $0 + $1.count }))
        var consumed = 0.0
        return sentences.enumerated().map { index, text in
            let start = line.start + (line.end - line.start) * consumed / total
            consumed += Double(text.count)
            let end = line.start + (line.end - line.start) * consumed / total
            var bytes = line.id.uuid
            withUnsafeMutableBytes(of: &bytes) { (data: UnsafeMutableRawBufferPointer) in
                data[14] ^= UInt8((index >> 8) & 255)
                data[15] ^= UInt8(index & 255)
            }
            var sentence = line
            sentence.id = UUID(uuid: bytes)
            sentence.start = start
            sentence.end = end
            sentence.text = text
            return sentence
        }
    }
}

enum RecordingSpeakerParagraphs {
    // Keep source sentence timings intact; only group consecutive attributed lines for display.
    static func lines(_ lines: [RecordingTranscriptLine]) -> [RecordingTranscriptLine] {
        var paragraphs: [RecordingTranscriptLine] = []
        for line in lines {
            if let currentAttribution = attribution(of: line), let last = paragraphs.indices.last,
               attribution(of: paragraphs[last]) == currentAttribution {
                paragraphs[last].text += line.text
                paragraphs[last].end = max(paragraphs[last].end, line.end)
            } else {
                paragraphs.append(line)
            }
        }
        return paragraphs
    }

    private static func attribution(of line: RecordingTranscriptLine) -> RecordingSpeakerAttribution? {
        if let ids = line.simultaneousSpeakerIDs, ids.count >= 2 {
            return .simultaneous(ids.sorted())
        }
        if let ids = line.candidateSpeakerIDs, ids.count >= 2 {
            let candidates = ids.prefix(2).sorted()
            return .candidates(candidates[0], candidates[1])
        }
        return line.speakerID.map { .single($0) }
    }
}

// Only remove a substantial exact overlap; uncertain boundaries retain the original text.
enum RecordingTranscriptFusion {
    static func append(_ next: String, to previous: String) -> String {
        let left = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = next.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty else { return right }
        guard !right.isEmpty else { return left }
        let maxLength = min(40, left.count, right.count)
        if maxLength >= 4 {
            for count in stride(from: maxLength, through: 4, by: -1) where left.suffix(count) == right.prefix(count) {
                return left + right.dropFirst(count)
            }
        }
        return left + right
    }
}

enum RecordingSpeakerAttribution: Equatable {
    case single(Int)
    case candidates(Int, Int)
    case simultaneous([Int])

    typealias Interval = (start: TimeInterval, end: TimeInterval, id: Int)

    // Diarization yields time intervals rather than calibrated probabilities.
    static func classify(start: TimeInterval, end: TimeInterval, speakers: [Interval]) -> Self? {
        let windowEnd = max(end, start + 0.001)
        var boundaries: [(time: TimeInterval, id: Int, change: Int)] = []
        var distances: [Int: TimeInterval] = [:]
        for interval in speakers where interval.end > interval.start {
            let lower = max(start, interval.start)
            let upper = min(windowEnd, interval.end)
            if upper > lower {
                boundaries.append((lower, interval.id, 1))
                boundaries.append((upper, interval.id, -1))
            }
            let distance = max(0, interval.start - windowEnd, start - interval.end)
            distances[interval.id] = min(distances[interval.id] ?? .infinity, distance)
        }

        // A sweep counts each voice only once, even if its intervals overlap.
        var active: [Int: Int] = [:]
        var coverage: [Int: TimeInterval] = [:]
        var simultaneous: [[Int]: TimeInterval] = [:]
        var previous = start
        for boundary in boundaries.sorted(by: { $0.time < $1.time }) {
            let duration = boundary.time - previous
            if duration > 0 {
                for id in active.keys { coverage[id, default: 0] += duration }
                if active.count > 1 { simultaneous[active.keys.sorted(), default: 0] += duration }
            }
            active[boundary.id, default: 0] += boundary.change
            if active[boundary.id] == 0 { active.removeValue(forKey: boundary.id) }
            previous = boundary.time
        }

        let ranked = coverage.sorted { lhs, rhs in
            lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value > rhs.value
        }
        if let top = ranked.first {
            let minimumOverlap = max(0.001, min(0.2, top.value * 0.3))
            let groups = simultaneous.filter { $0.value >= minimumOverlap }.sorted { lhs, rhs in
                if lhs.key.count != rhs.key.count { return lhs.key.count > rhs.key.count }
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key.lexicographicallyPrecedes(rhs.key)
            }
            if let group = groups.first { return .simultaneous(group.key) }
            if ranked.count >= 2, ranked[1].value >= top.value * 0.7 {
                return candidatePair(top.key, ranked[1].key)
            }
            return .single(top.key)
        }

        // A timestamp can fall in silence or outside the detected speech. Use the
        // nearest detected voices, keeping both when the timing cannot separate them.
        let nearest = distances.sorted { lhs, rhs in
            lhs.value == rhs.value ? lhs.key < rhs.key : lhs.value < rhs.value
        }
        guard let closest = nearest.first else { return nil }
        if nearest.count >= 2, nearest[1].value - closest.value <= 0.15 {
            return candidatePair(closest.key, nearest[1].key)
        }
        return .single(closest.key)
    }

    private static func candidatePair(_ first: Int, _ second: Int) -> Self {
        .candidates(min(first, second), max(first, second))
    }
}
