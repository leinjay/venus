import Foundation

/// 人声样本融合方案。样本以原音频中的范围保存，复用时才复制到请求文件的尾部。
enum SpeakerSampleFusion {
    struct Source: Codable, Equatable, Sendable {
        let fileName: String
        let start: TimeInterval
        let duration: TimeInterval

        var end: TimeInterval { start + duration }
    }

    struct Sample: Codable, Equatable, Sendable {
        let speakerID: Int
        let fileName: String
        let start: TimeInterval
        let end: TimeInterval
    }

    struct Reference: Codable, Equatable, Sendable {
        let speakerID: Int
        let start: TimeInterval
        let end: TimeInterval
    }

    struct Layout: Codable, Equatable, Sendable {
        let contentDuration: TimeInterval
        let references: [Reference]
    }

    struct Word {
        let start: TimeInterval
        let end: TimeInterval
        let text: String
    }

    struct Sentence {
        let line: RecordingTranscriptLine
        var words: [Word] = []
    }

    // Prefer a longer unambiguous utterance fully contained in an original file.
    // The resulting range stays valid even if more files are appended.
    static func samples(from lines: [RecordingTranscriptLine], sources: [Source], keeping previous: [Sample] = []) -> [Sample] {
        let sourceByName = Dictionary(sources.map { ($0.fileName, $0) }, uniquingKeysWith: { first, _ in first })
        let attributed = lines.filter { $0.speakerID != nil || !($0.simultaneousSpeakerIDs ?? []).isEmpty || !($0.candidateSpeakerIDs ?? []).isEmpty }
            .sorted { $0.start < $1.start }
        let currentIDs = Set(attributed.compactMap(\.speakerID))
        var kept: [Int: Sample] = [:]
        for sample in previous where currentIDs.contains(sample.speakerID) {
            guard let source = sourceByName[sample.fileName], sample.start.isFinite, sample.end.isFinite,
                  sample.start >= 0, sample.end > sample.start, sample.end <= source.duration else { continue }
            kept[sample.speakerID] = sample
        }

        var best: [Int: Sample] = [:]
        var sourceIndex = 0
        var maxEarlierEnd = 0.0
        for (index, line) in attributed.enumerated() {
            defer { maxEarlierEnd = max(maxEarlierEnd, line.end) }
            guard let id = line.speakerID, kept[id] == nil, line.text.count >= 3,
                  line.start.isFinite, line.end.isFinite,
                  (line.candidateSpeakerIDs ?? []).isEmpty, (line.simultaneousSpeakerIDs ?? []).isEmpty,
                  line.start >= maxEarlierEnd,
                  index + 1 == attributed.count || line.end <= attributed[index + 1].start else { continue }
            while sources.indices.contains(sourceIndex), sources[sourceIndex].end <= line.start { sourceIndex += 1 }
            guard sources.indices.contains(sourceIndex) else { break }
            let source = sources[sourceIndex]
            let start = max(0, line.start - source.start)
            let end = min(source.duration, line.end - source.start)
            let length = end - start
            guard length >= 1.2 else { continue }
            let duration = min(5, length)
            if let candidate = best[id], candidate.end - candidate.start >= duration { continue }
            let clipStart = start + (length - duration) / 2
            best[id] = Sample(speakerID: id, fileName: source.fileName, start: clipStart, end: clipStart + duration)
        }
        return kept.merging(best) { existing, _ in existing }.values.sorted { $0.speakerID < $1.speakerID }
    }

    static func fuse(_ sentences: [Sentence], layout: Layout, existingSpeakerIDs: Set<Int>) -> [RecordingTranscriptLine] {
        let order = sentences.sorted { $0.line.start < $1.line.start }
        let mappings = referenceMappings(order, references: layout.references)
        var usedIDs = existingSpeakerIDs
        var newIDs: [Int: Int] = [:]
        var nextID = 0
        let referenceStart = layout.references.map(\.start).min() ?? .infinity

        return order.compactMap { sentence in
            guard var line = contentLine(sentence, duration: layout.contentDuration, referenceStart: referenceStart) else { return nil }
            if let id = line.speakerID {
                if let mapped = mappings[id] ?? newIDs[id] {
                    line.speakerID = mapped
                } else {
                    while usedIDs.contains(nextID) { nextID += 1 }
                    newIDs[id] = nextID
                    usedIDs.insert(nextID)
                    line.speakerID = nextID
                }
            }
            return line
        }
    }

    private static func referenceMappings(_ sentences: [Sentence], references: [Reference]) -> [Int: Int] {
        guard let first = references.map(\.start).min() else { return [:] }
        let tail = sentences.filter { $0.line.end > first }
        var matches: [Int: Set<Int>] = [:]
        for reference in references {
            var overlap: [Int: TimeInterval] = [:]
            for sentence in tail {
                let line = sentence.line
                guard line.start < reference.end else { break }
                guard let id = line.speakerID, line.end > reference.start else { continue }
                overlap[id, default: 0] += min(reference.end, line.end) - max(reference.start, line.start)
            }
            let total = overlap.values.reduce(0, +)
            guard let best = overlap.max(by: { $0.value < $1.value }),
                  best.value >= min(0.8, (reference.end - reference.start) * 0.45),
                  best.value >= total * 0.7 else { continue }
            matches[best.key, default: []].insert(reference.speakerID)
        }
        // A cluster covering distinct reference speakers is ambiguous.
        return matches.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    private static func contentLine(_ sentence: Sentence, duration: TimeInterval, referenceStart: TimeInterval) -> RecordingTranscriptLine? {
        var line = sentence.line
        guard line.start < duration else { return nil }
        if line.end > referenceStart {
            // When ASR groups the first sample with the previous sentence, only
            // keep words whose timestamps belong to the actual recording.
            let words = sentence.words.filter { $0.start < duration && $0.end <= duration }
            line.text = words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            if let end = words.last?.end { line.end = end }
        }
        guard !line.text.isEmpty else { return nil }
        line.end = min(line.end, duration)
        return line
    }
}
