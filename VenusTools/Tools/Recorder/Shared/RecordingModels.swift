import Foundation

enum RecordingOrigin: String, Codable {
    case iPhone
    case appleWatch
}

enum RecordingTranscriptionModel: String, CaseIterable, Identifiable, Codable, Hashable {
    case zipformer
    case appleSpeech
    case whisperTiny
    case whisperBase
    case whisperSmall
    case whisperLargeTurbo
    case configuredService

    var id: String { rawValue }
    var title: String {
        switch self {
        case .zipformer: return "内置中文转写"
        case .appleSpeech: return "Apple Speech"
        case .whisperTiny: return "Whisper Tiny"
        case .whisperBase: return "Whisper Base"
        case .whisperSmall: return "Whisper Small"
        case .whisperLargeTurbo: return "Whisper Large v3 Turbo"
        case .configuredService: return "自定义转写服务"
        }
    }
    var detail: String {
        switch self {
        case .zipformer: return "默认 · 本机离线 · 安装后即可转写全文"
        case .appleSpeech: return "系统离线识别 · 需要语音识别权限"
        case .whisperTiny: return "本机离线 · 轻量快速 · 分段时间戳 · 首次下载模型"
        case .whisperBase: return "本机离线 · 速度与准确度平衡 · 分段时间戳"
        case .whisperSmall: return "本机离线 · 更高准确度 · 分段时间戳 · 需要更多存储"
        case .whisperLargeTurbo: return "本机离线 · 准确度优先 · 分段时间戳 · 首次下载约 626 MB"
        case .configuredService: return "使用内置 Qwen3-ASR 1.7B 离线转写"
        }
    }
    var whisperModelName: String? {
        switch self {
        case .zipformer, .appleSpeech: return nil
        case .whisperTiny: return "tiny"
        case .whisperBase: return "base"
        case .whisperSmall: return "small"
        case .whisperLargeTurbo: return "large-v3-v20240930_626MB"
        case .configuredService: return nil
        }
    }
    var supportsWordTimestamps: Bool { self == .appleSpeech }
}

enum RecordingAnalysisRole: String, Codable, Hashable {
    case user
    case assistant
}

struct RecordingAnalysisMessage: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var role: RecordingAnalysisRole
    var text: String
    var createdAt: Date = .now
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

enum RecordingVoiceEstimate: String, Codable, Sendable {
    case masculine
    case feminine
    case unknown

    var title: String {
        switch self {
        case .masculine: return "偏男声"
        case .feminine: return "偏女声"
        case .unknown: return "无法判断"
        }
    }

    var labelPrefix: String {
        switch self {
        case .masculine: return "男"
        case .feminine: return "女"
        case .unknown: return "说话人"
        }
    }
}

struct RecordingSpeakerProfile: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var speechDuration: TimeInterval
    var voiceEstimate: RecordingVoiceEstimate

    var label: String {
        let letter = String(UnicodeScalar(65 + (id % 26))!)
        return voiceEstimate == .unknown ? "说话人\(letter)" : "\(voiceEstimate.labelPrefix)\(letter)"
    }
}

struct RecordingAudioSegment: Codable, Identifiable, Equatable {
    var id: UUID
    var audioFileName: String
    var duration: TimeInterval
    var transcript: String
    var origin: RecordingOrigin
    var createdAt: Date
}

struct WatchRecordingTarget: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
}

struct VoiceRecording: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    var createdAt: Date
    var duration: TimeInterval
    var note: String = ""
    var audioFileName: String
    var transcript: String
    var summary: String
    var origin: RecordingOrigin
    var supplementalSegments: [RecordingAudioSegment] = []
    var supplementForID: UUID? = nil
    var baseTranscript: String? = nil
    var speakerTranscript: String? = nil
    var speakerCount: Int? = nil
    var transcriptLines: [RecordingTranscriptLine] = []
    var speakerProfiles: [RecordingSpeakerProfile] = []
    var qwenTranscriptionPending = false
    var qwenTranscriptionCompleted = false

    var audioFileNames: [String] { [audioFileName] + supplementalSegments.map(\.audioFileName) }
    var hasUntranscribedSupplement: Bool {
        if qwenTranscriptionCompleted && !qwenTranscriptionPending { return false }
        return supplementalSegments.contains { $0.transcript.isEmpty }
    }
    var transcriptForAnalysis: String { speakerTranscript ?? transcript }
}

extension VoiceRecording {
    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, duration, note, audioFileName, transcript, summary, origin, supplementalSegments, supplementForID, baseTranscript, speakerTranscript, speakerCount, transcriptLines, speakerProfiles, qwenTranscriptionPending, qwenTranscriptionCompleted
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        title = try values.decode(String.self, forKey: .title)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        duration = try values.decode(TimeInterval.self, forKey: .duration)
        note = try values.decodeIfPresent(String.self, forKey: .note) ?? ""
        audioFileName = try values.decode(String.self, forKey: .audioFileName)
        transcript = try values.decode(String.self, forKey: .transcript)
        summary = try values.decode(String.self, forKey: .summary)
        origin = try values.decode(RecordingOrigin.self, forKey: .origin)
        supplementalSegments = try values.decodeIfPresent([RecordingAudioSegment].self, forKey: .supplementalSegments) ?? []
        supplementForID = try values.decodeIfPresent(UUID.self, forKey: .supplementForID)
        baseTranscript = try values.decodeIfPresent(String.self, forKey: .baseTranscript)
        speakerTranscript = try values.decodeIfPresent(String.self, forKey: .speakerTranscript)
        speakerCount = try values.decodeIfPresent(Int.self, forKey: .speakerCount)
        transcriptLines = try values.decodeIfPresent([RecordingTranscriptLine].self, forKey: .transcriptLines) ?? []
        speakerProfiles = try values.decodeIfPresent([RecordingSpeakerProfile].self, forKey: .speakerProfiles) ?? []
        qwenTranscriptionPending = try values.decodeIfPresent(Bool.self, forKey: .qwenTranscriptionPending) ?? false
        qwenTranscriptionCompleted = try values.decodeIfPresent(Bool.self, forKey: .qwenTranscriptionCompleted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(title, forKey: .title)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(duration, forKey: .duration)
        try values.encode(note, forKey: .note)
        try values.encode(audioFileName, forKey: .audioFileName)
        try values.encode(transcript, forKey: .transcript)
        try values.encode(summary, forKey: .summary)
        try values.encode(origin, forKey: .origin)
        try values.encode(supplementalSegments, forKey: .supplementalSegments)
        try values.encodeIfPresent(supplementForID, forKey: .supplementForID)
        try values.encodeIfPresent(baseTranscript, forKey: .baseTranscript)
        try values.encodeIfPresent(speakerTranscript, forKey: .speakerTranscript)
        try values.encodeIfPresent(speakerCount, forKey: .speakerCount)
        try values.encode(transcriptLines, forKey: .transcriptLines)
        try values.encode(speakerProfiles, forKey: .speakerProfiles)
        try values.encode(qwenTranscriptionPending, forKey: .qwenTranscriptionPending)
        try values.encode(qwenTranscriptionCompleted, forKey: .qwenTranscriptionCompleted)
    }
}

struct VoiceRecordingCatalog: Codable {
    var schema = 1
    var recordings: [VoiceRecording] = []
}

enum RecordingStorage {
    static var root: URL {
        #if os(watchOS)
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VenusRecordings", isDirectory: true)
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VenusRecordings", isDirectory: true)
        #endif
    }

    static var audioDirectory: URL { root.appendingPathComponent("Audio", isDirectory: true) }
    static var incomingDirectory: URL { root.appendingPathComponent("Incoming", isDirectory: true) }
    static var catalogURL: URL { root.appendingPathComponent("recordings-v1.json") }
    static var analysisHistoryURL: URL { root.appendingPathComponent("analysis-history-v1.json") }

    static func prepare() throws {
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: incomingDirectory, withIntermediateDirectories: true)
    }

    static func audioURL(for recording: VoiceRecording) -> URL {
        audioDirectory.appendingPathComponent(recording.audioFileName)
    }

    static func audioURLs(for recording: VoiceRecording) -> [URL] {
        recording.audioFileNames.map { audioDirectory.appendingPathComponent($0) }
    }
}

extension Notification.Name {
    static let watchRecordingArrived = Notification.Name("venus.recordings.watch-arrived")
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
