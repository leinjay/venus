import Foundation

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
    static func recordingID(forAudioFileName name: String) -> UUID? {
        // Older ordinary-quality copies carried the name of their original audio file.
        let legacySuffix = ".ordinary.m4a"
        let original = name.hasSuffix(legacySuffix) ? String(name.dropLast(legacySuffix.count)) : name
        return UUID(uuidString: (original as NSString).deletingPathExtension)
    }

    static var incomingDirectory: URL { root.appendingPathComponent("Incoming", isDirectory: true) }
    static var catalogURL: URL { root.appendingPathComponent("recordings-v1.json") }
    static var analysisHistoryURL: URL { root.appendingPathComponent("analysis-history-v1.json") }
    static var analysisTemplatesURL: URL { root.appendingPathComponent("analysis-templates-v1.json") }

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

    static func audioFileSize(for fileNames: [String]) async -> Int64? {
        let directory = audioDirectory
        return await Task.detached(priority: .utility) {
            guard !fileNames.isEmpty else { return nil as Int64? }
            var total: Int64 = 0
            for fileName in fileNames {
                let url = directory.appendingPathComponent(fileName)
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return nil }
                total += Int64(size)
            }
            return total
        }.value
    }
}

extension Notification.Name {
    static let watchRecordingArrived = Notification.Name("venus.recordings.watch-arrived")
}
