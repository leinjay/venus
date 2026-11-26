import Foundation

enum RecordingTime {
    static func wholeSeconds(_ time: TimeInterval) -> Int {
        guard time >= 0 else { return 0 }
        return Int(exactly: time.rounded(.towardZero)) ?? 0
    }
}

enum RecordingOrigin: String, CaseIterable, Codable, Sendable {
    case iPhone
    case callRecording
    case appleWatch

    var title: String {
        switch self {
        case .iPhone: return "iPhone录音"
        case .callRecording: return "通话录音"
        case .appleWatch: return "iWatch录音"
        }
    }

    var symbol: String {
        switch self {
        case .iPhone: return "waveform"
        case .callRecording: return "phone"
        case .appleWatch: return "applewatch"
        }
    }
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
        let letter: String
        if (0..<26).contains(id), let scalar = UnicodeScalar(65 + id) {
            letter = String(scalar)
        } else {
            letter = " \(Self.ordinal(id))"
        }
        return voiceEstimate == .unknown ? "说话人\(letter)" : "\(voiceEstimate.labelPrefix)\(letter)"
    }

    static func ordinal(_ id: Int) -> String {
        id == Int.max ? String(UInt(id) + 1) : String(id + 1)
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

struct RecordingCloudInput: Codable, Equatable, Sendable {
    let start: TimeInterval
    let sources: [SpeakerSampleFusion.Source]
    let layout: SpeakerSampleFusion.Layout
}

struct RecordingCloudJob: Codable, Equatable {
    var id = UUID()
    var taskID: String?
    var submittedAt: Date?
    var forceFull: Bool?
    var requestedFileCount: Int?
    var input: RecordingCloudInput?
}

enum RecordingCaptureQuality: CaseIterable, Identifiable, Hashable, Sendable {
    case high
    case ordinary

    var id: Self { self }

    var title: String {
        switch self {
        case .high: return "高品质"
        case .ordinary: return "普通质量"
        }
    }

    func fileName(for id: UUID) -> String {
        let fileExtension = self == .high ? "wav" : "m4a"
        return "\(id.uuidString).\(fileExtension)"
    }
}

struct VoiceRecording: Codable, Identifiable, Equatable {
    var id: UUID
    var displayID: Int? = nil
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
    var cloudTranscription: RecordingCloudJob?
    var transcribedFileCount: Int?
    var transcriptionCachedAt: Date?
    var speakerSamples: [SpeakerSampleFusion.Sample] = []

    var confirmedTranscribedFileCount: Int {
        let fallback = qwenTranscriptionCompleted && !qwenTranscriptionPending ? audioFileNames.count : 0
        return max(0, min(audioFileNames.count, transcribedFileCount ?? fallback))
    }

    var audioFileNames: [String] { [audioFileName] + supplementalSegments.map(\.audioFileName) }

    var hasUntranscribedSupplement: Bool {
        if qwenTranscriptionCompleted && !qwenTranscriptionPending { return false }
        return supplementalSegments.contains { $0.transcript.isEmpty }
    }
    var transcriptForAnalysis: String { speakerTranscript ?? transcript }

    var searchableText: String {
        [title, note, transcript, speakerTranscript ?? "", summary, displayID.map { "#\($0)" } ?? ""].joined(separator: " ")
    }
}

extension VoiceRecording {
    private enum CodingKeys: String, CodingKey {
        case id, displayID, title, createdAt, duration, note, audioFileName, transcript, summary, origin, supplementalSegments, supplementForID, baseTranscript, speakerTranscript, speakerCount, transcriptLines, speakerProfiles, qwenTranscriptionPending, qwenTranscriptionCompleted, cloudTranscription, transcribedFileCount, transcriptionCachedAt, speakerSamples
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        displayID = try values.decodeIfPresent(Int.self, forKey: .displayID)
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
        cloudTranscription = try values.decodeIfPresent(RecordingCloudJob.self, forKey: .cloudTranscription)
        transcribedFileCount = try values.decodeIfPresent(Int.self, forKey: .transcribedFileCount)
        transcriptionCachedAt = try values.decodeIfPresent(Date.self, forKey: .transcriptionCachedAt)
        speakerSamples = try values.decodeIfPresent([SpeakerSampleFusion.Sample].self, forKey: .speakerSamples) ?? []
        qwenTranscriptionCompleted = try values.decodeIfPresent(Bool.self, forKey: .qwenTranscriptionCompleted) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encodeIfPresent(displayID, forKey: .displayID)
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
        try values.encodeIfPresent(cloudTranscription, forKey: .cloudTranscription)
        try values.encodeIfPresent(transcribedFileCount, forKey: .transcribedFileCount)
        try values.encodeIfPresent(transcriptionCachedAt, forKey: .transcriptionCachedAt)
        if !speakerSamples.isEmpty { try values.encode(speakerSamples, forKey: .speakerSamples) }
    }
}

struct VoiceRecordingCatalog: Codable {
    private static let firstDisplayID = 100

    var schema = 1
    var recordings: [VoiceRecording] = []

    @discardableResult
    mutating func assignDisplayIDs() -> Bool {
        var used: Set<Int> = []
        let unnumbered = recordings.indices.filter { index in
            guard let number = recordings[index].displayID, number >= Self.firstDisplayID else { return true }
            return !used.insert(number).inserted
        }.sorted {
            let first = recordings[$0]
            let second = recordings[$1]
            if first.createdAt == second.createdAt { return first.id.uuidString < second.id.uuidString }
            return first.createdAt < second.createdAt
        }

        var number = Self.firstDisplayID
        for index in unnumbered {
            while used.contains(number) { number += 1 }
            recordings[index].displayID = number
            number += 1
        }
        return !unnumbered.isEmpty
    }
}
