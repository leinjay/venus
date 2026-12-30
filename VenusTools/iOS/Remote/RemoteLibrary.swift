import Foundation

struct RemoteTask: Codable {
    let task: ReminderItem
    let history: [TaskVersion]
    let executions: [TaskExecutionRecord]
}

struct RemoteRecord {
    let data: Data
    let files: [URL]
    var fingerprint: String { data.venusDigest }

    init<T: Encodable>(_ value: T, files: [URL] = []) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        data = try encoder.encode(value)
        self.files = files
    }
}

// The wire key never becomes a filesystem path. Resolve attachments only after decoding
// and validating the owning model, in exactly the same order on both devices.
enum RemoteKey {
    case preference(SyncedPreference)
    case task(UUID), chat(UUID), daily(String), audio(UUID), analysis(UUID), meeting(UUID), document(UUID, UUID)

    init(_ raw: String) throws {
        let parts = raw.components(separatedBy: "/")
        guard parts.count >= 2 else { throw RemoteFailure.invalid }
        if parts[0] == "preference", parts.count == 2, let key = SyncedPreference(rawValue: parts[1]) {
            self = .preference(key)
            return
        }
        if parts[0] == "daily", parts.count == 2, PerspectiveDate.isValidEdition(parts[1]) {
            self = .daily(parts[1])
            return
        }
        guard let id = UUID(uuidString: parts[1]), parts[1] == id.uuidString else { throw RemoteFailure.invalid }
        if parts.count == 3, parts[0] == "document", let doc = UUID(uuidString: parts[2]), parts[2] == doc.uuidString {
            self = .document(id, doc)
            return
        }
        guard parts.count == 2 else { throw RemoteFailure.invalid }
        switch parts[0] {
        case "task": self = .task(id)
        case "chat": self = .chat(id)
        case "audio": self = .audio(id)
        case "analysis": self = .analysis(id)
        case "meeting": self = .meeting(id)
        default: throw RemoteFailure.invalid
        }
    }
}

@MainActor
struct RemoteLibrary {
    let tasks: TaskStore
    let audio: RecordingStore
    private var directory: URL { tasks.remoteDirectory }
    private let fm = FileManager.default

    init(tasks: TaskStore, audio: RecordingStore) {
        self.tasks = tasks
        self.audio = audio
    }

    func keys() throws -> Set<String> {
        guard tasks.canSync, audio.canSync else { throw RemoteFailure.unavailable }
        var result = Set(SyncedPreference.snapshot().keys.map(\.record))
        for item in tasks.database.tasks {
            result.insert("task/" + item.id.uuidString)
            if fm.fileExists(atPath: chatURL(item.id).path) { result.insert("chat/" + item.id.uuidString) }
        }
        for name in try fm.contentsOfDirectory(atPath: directory.path)
            where name.hasPrefix("daily-conversation-") && name.hasSuffix(".json") {
            let day = String(name.dropFirst("daily-conversation-".count).dropLast(5))
            if PerspectiveDate.isValidEdition(day) { result.insert("daily/" + day) }
        }
        for item in audio.recordings {
            let id = item.id.uuidString
            result.insert("audio/" + id)
            if fm.fileExists(atPath: MeetingExtraction.url(for: item.id).path) { result.insert("meeting/" + id) }
            for doc in try RecordingDocumentLibrary.list(for: item.id) {
                result.insert("document/" + id + "/" + doc.id.uuidString)
            }
        }
        for item in audio.analysisHistory { result.insert("analysis/" + item.recordingID.uuidString) }
        return result
    }

    private func chatURL(_ id: UUID) -> URL { directory.appendingPathComponent("conversation-\(id.uuidString).json") }
    private func dailyURL(_ day: String) -> URL { directory.appendingPathComponent("daily-conversation-\(day).json") }
    private func documentRoot(_ id: UUID, _ doc: UUID) -> URL {
        RecordingDocumentLibrary.directory(for: id).appendingPathComponent(doc.uuidString, isDirectory: true)
    }

    private func imageFiles(_ messages: [TaskMessage]) throws -> [URL] {
        try messages.flatMap { $0.images ?? [] }.map { image in
            guard image.filename.range(of: #"\Aimage-[0-9a-fA-F-]{36}\.jpg\z"#, options: .regularExpression) != nil
            else { throw RemoteFailure.invalid }
            return tasks.imageURL(image)
        }
    }

    private func audioFiles(_ item: VoiceRecording) throws -> [URL] {
        let ids = [item.id] + item.supplementalSegments.map(\.id)
        for (name, id) in zip(item.audioFileNames, ids) {
            guard name.range(of: #"\A[0-9a-fA-F-]{36}(?:\.ordinary)?\.[A-Za-z0-9]{1,12}\z"#, options: .regularExpression) != nil,
                  RecordingStorage.recordingID(forAudioFileName: name) == id else { throw RemoteFailure.invalid }
        }
        return RecordingStorage.audioURLs(for: item)
    }

    private func documentFile(_ value: RecordingGeneratedDocument, id: UUID) throws -> URL {
        let name = value.fileName
        guard name == (name as NSString).lastPathComponent, !name.contains("\\"),
              RecordingDocumentFormat(rawValue: (name as NSString).pathExtension.lowercased()) != nil else {
            throw RemoteFailure.invalid
        }
        return RecordingDocumentLibrary.url(for: value, recordingID: id)
    }

    func read(_ key: RemoteKey) throws -> RemoteRecord? {
        guard tasks.canSync, audio.canSync else { throw RemoteFailure.unavailable }
        switch key {
        case .preference(let preference):
            return try preference.value().map { try RemoteRecord($0) }
        case .task(let id):
            guard let item = tasks.database.tasks.first(where: { $0.id == id }) else { return nil }
            return try RemoteRecord(RemoteTask(task: item, history: tasks.versions(id), executions: tasks.executions(id)))
        case .chat(let id):
            guard let value = try tasks.conversation(id) else { return nil }
            return try RemoteRecord(value, files: imageFiles(value.messages))
        case .daily(let day):
            guard let value = try tasks.dailyConversation(day) else { return nil }
            return try RemoteRecord(value, files: imageFiles(value.messages))
        case .audio(let id):
            guard var item = audio.recording(id) else { return nil }
            item.cloudTranscription = nil // processing jobs belong to the originating device
            return try RemoteRecord(item, files: audioFiles(item))
        case .analysis(let id):
            guard let value = audio.analysisHistory.first(where: { $0.recordingID == id }) else { return nil }
            return try RemoteRecord(value.current)
        case .meeting(let id):
            guard let value = try MeetingExtraction.load(for: id) else { return nil }
            return try RemoteRecord(value)
        case .document(let id, let doc):
            let path = documentRoot(id, doc).appendingPathComponent("document.json")
            guard fm.fileExists(atPath: path.path) else { return nil }
            let value = try JSONDecoder().decode(RecordingGeneratedDocument.self, from: Data(contentsOf: path))
            guard value.id == doc else { throw RemoteFailure.invalid }
            return try RemoteRecord(value, files: [documentFile(value, id: id)])
        }
    }

    struct Change {
        let files: [URL]
        let commit: @MainActor () throws -> Void
        init(_ files: [URL] = [], commit: @escaping @MainActor () throws -> Void) {
            self.files = files
            self.commit = commit
        }
    }

    func prepare(_ key: RemoteKey, data: Data?) throws -> Change {
        func decode<T: Decodable>(_ type: T.Type) throws -> T? {
            try data.map { try JSONDecoder().decode(type, from: $0) }
        }
        func write(_ url: URL) throws {
            if let data {
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } else if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
        }
        switch key {
        case .preference(let preference):
            let value = try decode(String.self)
            return Change { try preference.apply(value) }
        case .task(let id):
            let value = try decode(RemoteTask.self)
            if let value {
                guard value.task.id == id, value.task.revision >= 0, value.task.revision < Int.max - 1,
                      value.history.allSatisfy({ $0.task.id == id }) else { throw RemoteFailure.invalid }
            }
            return Change { try tasks.applyRemoteTask(value, id: id) }
        case .chat(let id):
            let value = try decode(TaskConversation.self)
            if let value, value.taskID != id { throw RemoteFailure.invalid }
            return Change(try imageFiles(value?.messages ?? [])) { try write(chatURL(id)) }
        case .daily(let day):
            let value = try decode(TaskDailyConversation.self)
            if let value, value.day != day { throw RemoteFailure.invalid }
            return Change(try imageFiles(value?.messages ?? [])) { try write(dailyURL(day)) }
        case .audio(let id):
            let value = try decode(VoiceRecording.self)
            if let value {
                guard value.id == id, value.cloudTranscription == nil else { throw RemoteFailure.invalid }
            }
            return Change(try value.map(audioFiles) ?? []) { try audio.applyRemoteRecording(value, id: id) }
        case .analysis(let id):
            let value = try decode(RecordingAnalysisArchive.self)
            if let value, value.id != id || value.recordingID != id { throw RemoteFailure.invalid }
            return Change { try audio.applyRemoteAnalysis(value, id: id) }
        case .meeting(let id):
            _ = try decode(MeetingExtraction.self)
            return Change { try write(MeetingExtraction.url(for: id)) }
        case .document(let id, let doc):
            let root = documentRoot(id, doc)
            guard let value = try decode(RecordingGeneratedDocument.self) else {
                return Change { if fm.fileExists(atPath: root.path) { try fm.removeItem(at: root) } }
            }
            guard value.id == doc else { throw RemoteFailure.invalid }
            return Change([try documentFile(value, id: id)]) { try write(root.appendingPathComponent("document.json")) }
        }
    }
}
