import Foundation

struct TaskConversationArchive {
    let directory: URL
    private func file(_ taskID: UUID) -> URL { directory.appendingPathComponent("conversation-\(taskID.uuidString).json") }
    func load(_ taskID: UUID) throws -> TaskConversation? {
        let url = file(taskID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let value = try JSONDecoder().decode(TaskConversation.self, from: Data(contentsOf: url))
        guard value.taskID == taskID else { throw TaskFailure("对话归属校验失败，原文件已保留") }
        return value
    }
    func save(_ value: TaskConversation) throws {
        if let old = try load(value.taskID), old.id != value.id { throw TaskFailure("会话标识不一致，原对话已保留") }
        var snapshot = value; snapshot.messages = TaskConversation.recovered(value.messages)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(snapshot).write(to: file(value.taskID), options: options)
    }
    func remove(_ taskID: UUID) throws {
        let url = file(taskID)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

struct TaskDailyConversationArchive {
    let directory: URL
    private func file(_ day: String) throws -> URL {
        guard day.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else {
            throw TaskFailure("今日对话日期无效")
        }
        return directory.appendingPathComponent("daily-conversation-\(day).json")
    }
    func load(_ day: String) throws -> TaskDailyConversation? {
        let url = try file(day)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var value = try JSONDecoder().decode(TaskDailyConversation.self, from: Data(contentsOf: url))
        guard value.day == day else { throw TaskFailure("今日对话归属校验失败，原文件已保留") }
        value.messages = TaskConversation.recovered(value.messages)
        return value
    }
    func save(_ value: TaskDailyConversation) throws {
        let url = try file(value.day)
        _ = try load(value.day) // Preserve corrupt or wrongly scoped existing files.
        var snapshot = value
        snapshot.messages = TaskConversation.recovered(value.messages)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(snapshot).write(to: url, options: options)
    }
    func list() throws -> [TaskDailyConversation] {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        let days = files.compactMap { url -> String? in
            let name = url.lastPathComponent
            guard name.hasPrefix("daily-conversation-"), name.hasSuffix(".json") else { return nil }
            let day = String(name.dropFirst("daily-conversation-".count).dropLast(5))
            return day.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) == nil ? nil : day
        }
        return try days.compactMap { try load($0) }.sorted { $0.day > $1.day }
    }
    func remove(_ day: String) throws {
        let url = try file(day)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
