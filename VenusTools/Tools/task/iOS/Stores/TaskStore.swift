import Foundation
import Combine
import WatchConnectivity
import UserNotifications

struct TaskBatchSaveFailure: LocalizedError {
    let taskID: UUID
    let error: Error
    var errorDescription: String? { error.localizedDescription }
}

final class TaskStore: NSObject, ObservableObject, WCSessionDelegate, UNUserNotificationCenterDelegate {
    @Published private(set) var database = TaskDatabase()
    @Published private(set) var syncMessage = "提醒保存在 iPhone"
    @Published private(set) var notificationMessage = ""
    @Published var errorMessage: String?
    @Published var notificationTaskID: UUID?
    @Published var notificationSummaryRequested = false
    private let directory: URL
    private let dataURL: URL
    private let session = WCSession.default
    private let notifications: TaskNotifications
    private var writable = true
    private var hasLoadedTasks = false
    private var watchRecordingTargets: [WatchRecordingTarget] = []
    var reminders: [ReminderItem] { database.tasks.filter { $0.deletedAt == nil } }
    var deleted: [ReminderItem] { database.tasks.filter { $0.deletedAt != nil } }
    var revision: Int { database.revision }
    var remoteDirectory: URL { directory }
    var canSync: Bool { writable && hasLoadedTasks }

    func applyRemoteTask(_ value: RemoteTask?, id: UUID) throws {
        var next = database
        let key = id.uuidString
        let position = next.tasks.firstIndex { $0.id == id } ?? next.tasks.endIndex
        next.tasks.removeAll { $0.id == id }
        next.history[key] = value?.history
        next.executionHistory[key] = value?.executions
        next.revision = max(next.revision, value?.task.revision ?? 0)
        try next.advanceRevision()
        if var task = value?.task {
            // Watch snapshots use a device-local monotonic revision.
            task.revision = next.revision
            next.tasks.insert(task, at: position)
        }
        try commit(next, notifyRemote: false)
    }

    override init() {
        directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Reminders", isDirectory: true)
        dataURL = directory.appendingPathComponent("tasks-v2.json")
        notifications = TaskNotifications(directory: directory)
        super.init()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: dataURL.path) {
                let loaded = try JSONDecoder().decode(TaskDatabase.self, from: Data(contentsOf: dataURL))
                guard loaded.schema == 2 else { throw TaskFailure("任务数据库版本不兼容，请保留原文件") }
                database = loaded
            } else {
                var migrated = TaskDatabase()
                if let old = UserDefaults.standard.data(forKey: "venus.tools.reminders.v1") {
                    migrated.tasks = try JSONDecoder().decode([ReminderItem].self, from: old)
                }
                try TaskDatabase.validateTaskIDs(migrated.tasks)
                migrated.assignDisplayIDs()
                for task in migrated.tasks {
                    migrated.executionHistory[task.id.uuidString] = TaskExecutionHistory.migrate(task: task, versions: [])
                }
                try write(migrated); database = migrated
            }
            hasLoadedTasks = true
            var clean = database
            let now = Date()
            let expiredIDs = Set(clean.tasks.filter { $0.deletedAt.map { now.timeIntervalSince($0) > 30 * 86_400 } == true }.map(\.id))
            if !expiredIDs.isEmpty {
                clean.tasks.removeAll { expiredIDs.contains($0.id) }
                for id in expiredIDs {
                    clean.history.removeValue(forKey: id.uuidString)
                    clean.executionHistory.removeValue(forKey: id.uuidString)
                }
                try clean.advanceRevision()
            }
            try write(clean); database = clean
            for id in expiredIDs {
                RemoteSync.rememberDeletion("task/" + id.uuidString)
                do { try removeConversation(id); RemoteSync.rememberDeletion("chat/" + id.uuidString) } catch {}
            }
            clearExpiredDrafts()
        } catch {
            writable = false
            errorMessage = "无法读取或迁移任务：\(error.localizedDescription)。原数据已保留。"
        }
        UNUserNotificationCenter.current().delegate = self
        if WCSession.isSupported() { session.delegate = self; session.activate() }
        refreshNotifications(requestPermission: true)
    }

    func item(_ id: UUID) -> ReminderItem? { reminders.first { $0.id == id } }
    func executions(_ id: UUID) -> [TaskExecutionRecord] { database.executionHistory[id.uuidString] ?? [] }
    func versions(_ id: UUID) -> [TaskVersion] { database.history[id.uuidString] ?? [] }
    func unfinishedPrerequisites(_ task: ReminderItem) -> Int {
        task.prerequisiteIDs.filter { item($0)?.isDone == false }.count
    }

    private func write(_ value: TaskDatabase) throws {
        guard writable else { throw TaskFailure("数据暂不可写，请先处理读取错误") }
        try JSONEncoder().encode(value).write(to: dataURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func commit(_ value: TaskDatabase, notifyRemote: Bool = true) throws {
        var next = value
        next.assignDisplayIDs()
        try write(next)
        database = next
        if notifyRemote { NotificationCenter.default.post(name: .venusLibraryChanged, object: nil) }
        publishSnapshot()
        refreshNotifications()
    }

    func save(_ draft: TaskDraft, resolving choices: Set<TaskField> = [], consumingDraft: Bool = true) throws -> UUID {
        let now = Date()
        var next = database
        let task = try stageSave(draft.task, base: draft.base, choices: choices, among: reminders, at: now, into: &next)
        try saveConversation(draft, for: task.id)
        try commit(next)
        if consumingDraft { try? discardDraft(draft.key) }
        if !task.isDone, task.schedule.nextOccurrence(after: now) != nil { refreshNotifications(requestPermission: true) }
        return task.id
    }

    func saveInstallationReminder(key: String, title: String, details: String, due: Date) throws {
        guard canSync else { throw TaskFailure("任务库暂不可写") }
        let old = database.tasks.filter { $0.installationReminder == key }
        let removed = Set(old.map(\.id))
        var next = database
        next.tasks.removeAll { removed.contains($0.id) }
        for id in removed {
            next.history[id.uuidString] = nil
            next.executionHistory[id.uuidString] = nil
        }
        let now = Date()
        var task = ReminderItem(title: title, dueAt: due)
        task.installationReminder = key
        task.body = details
        task.priority = .high
        let saved = try stageSave(task, base: nil, choices: [], among: next.tasks, at: now, into: &next)
        for index in next.tasks.indices where !removed.isDisjoint(with: next.tasks[index].prerequisiteIDs) {
            next.tasks[index].prerequisiteIDs.removeAll { removed.contains($0) }
            next.tasks[index].revision = saved.revision
            next.tasks[index].fieldVersions[TaskField.prerequisiteIDs.rawValue] = saved.revision
        }
        try commit(next)
        for id in removed {
            RemoteSync.rememberDeletion("task/" + id.uuidString)
            try? discardDraft(id.uuidString)
            do { try removeConversation(id); RemoteSync.rememberDeletion("chat/" + id.uuidString) }
            catch { errorMessage = error.localizedDescription }
        }
        refreshNotifications(requestPermission: true)
    }

    func saveBatch(_ draft: TaskDraft) throws {
        let tasks = draft.tasks
        guard draft.supportsTaskList, tasks.count > 1 else { throw TaskFailure("当前没有多条任务可保存") }
        try TaskDatabase.validateTaskIDs(tasks)
        let now = Date()
        let candidates = reminders + tasks
        var next = database
        let saved = try tasks.map { task in
            do { return try stageSave(task, base: nil, choices: [], among: candidates, at: now, into: &next) }
            catch { throw TaskBatchSaveFailure(taskID: task.id, error: error) }
        }
        var archived: [UUID] = []
        do {
            for task in saved where !draft.messages.isEmpty {
                try saveConversation(draft, for: task.id)
                archived.append(task.id)
            }
            try commit(next)
        } catch {
            for id in archived { try? removeConversation(id) }
            throw error
        }
        try? discardDraft(draft.key)
        if saved.contains(where: { !$0.isDone && $0.schedule.nextOccurrence(after: now) != nil }) {
            refreshNotifications(requestPermission: true)
        }
    }

    private func stageSave(_ original: ReminderItem, base: ReminderItem?, choices: Set<TaskField>, among candidates: [ReminderItem],
                           at now: Date, into next: inout TaskDatabase) throws -> ReminderItem {
        var task = original
        let old = item(task.id)
        if let base {
            guard let latest = old, latest.lifecycle == base.lifecycle else { throw TaskFailure("任务已删除或重新恢复，请重新打开") }
            let (merged, conflicts) = TaskRules.merge(base: base, draft: task, latest: latest)
            guard conflicts.allSatisfy(choices.contains) else { throw TaskFailure("任务已在其他位置更新，请重新核对冲突属性") }
            task = merged
            for field in conflicts where choices.contains(field) { field.copy(from: original, to: &task) }
        } else if next.tasks.contains(where: { $0.id == task.id }) { throw TaskFailure("任务已保存，请重新打开") }
        task.displayID = old?.displayID
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        // New drafts (including drafts from older versions) always originate in this app.
        task.source = old?.source ?? ReminderItem.localSource
        task.tags = TaskRules.normalizedTags(task.tags)
        try TaskRules.validate(task, among: candidates, previous: old)
        let completesCycle = task.isDone && old?.isDone != true && task.schedule.recurrence != .once
        var completedCycle: ReminderItem?
        if completesCycle {
            var completed = task
            completed.completedAt = now
            completedCycle = completed
            task = try TaskRules.nextCycle(afterCompleting: completed, now: now)
        }
        try next.advanceRevision()
        task.revision = next.revision
        for field in TaskField.allCases where old.map({ field.value($0) != field.value(task) }) ?? true {
            task.fieldVersions[field.rawValue] = next.revision
        }
        let changesCycle = old.map { $0.schedule != task.schedule && ($0.schedule.recurrence != .once || task.schedule.recurrence != .once) } ?? false
        if completesCycle || changesCycle { task.fieldVersions[TaskField.isDone.rawValue] = next.revision }
        if old?.isDone != task.isDone { task.completedAt = task.isDone ? now : nil }
        if old?.addedAt != task.addedAt { task.addedAtInferred = false }
        if let old, old.schedule != task.schedule || (old.isDone && !task.isDone) { task.notificationVersion = UUID() }
        next.tasks.removeAll { $0.id == task.id }; next.tasks.append(task)
        var history = next.history[task.id.uuidString] ?? []
        if var completed = completedCycle {
            completed.revision = next.revision
            completed.fieldVersions = task.fieldVersions
            history.insert(TaskVersion(source: "iPhone 完成本次周期", task: completed), at: 0)
        }
        history.insert(TaskVersion(source: completesCycle ? "自动安排下一次" : "iPhone 保存", task: task), at: 0)
        next.history[task.id.uuidString] = Array(history.prefix(20))
        var executions = next.executionHistory[task.id.uuidString] ?? []
        TaskExecutionHistory.capture(previous: old, current: task, completedCycle: completedCycle,
                                     at: now, source: "iPhone", into: &executions)
        next.executionHistory[task.id.uuidString] = executions
        return task
    }

    func toggle(_ task: ReminderItem) {
        guard loadDraft(task.id.uuidString) == nil else { errorMessage = "此任务有未保存草稿，请先进入编辑保存或放弃草稿"; return }
        var draft = TaskDraft(); draft.base = task; draft.task = task; draft.task.isDone.toggle()
        do { _ = try save(draft) } catch { errorMessage = error.localizedDescription }
    }

    func remove(_ task: ReminderItem) {
        do {
            var next = database
            try next.advanceRevision()
            for index in next.tasks.indices {
                if next.tasks[index].id == task.id { next.tasks[index].deletedAt = Date(); next.tasks[index].revision = next.revision }
                if next.tasks[index].prerequisiteIDs.contains(task.id) {
                    next.tasks[index].prerequisiteIDs.removeAll { $0 == task.id }
                    next.tasks[index].revision = next.revision
                    next.tasks[index].fieldVersions[TaskField.prerequisiteIDs.rawValue] = next.revision
                }
            }
            // Deleted tasks never reconnect their former prerequisites on restore.
            if let index = next.tasks.firstIndex(where: { $0.id == task.id }) { next.tasks[index].prerequisiteIDs = [] }
            try commit(next)
            RemoteSync.rememberDeletion("task/" + task.id.uuidString)
            try? discardDraft(task.id.uuidString)
        } catch { errorMessage = error.localizedDescription }
    }

    func restore(_ task: ReminderItem) {
        do {
            var next = database
            try next.advanceRevision()
            guard let index = next.tasks.firstIndex(where: { $0.id == task.id }) else { return }
            next.tasks[index].deletedAt = nil; next.tasks[index].lifecycle = UUID()
            next.tasks[index].prerequisiteIDs = []; next.tasks[index].revision = next.revision
            try commit(next)
        } catch { errorMessage = error.localizedDescription }
    }

    func permanentlyDelete(_ task: ReminderItem) {
        do {
            var next = database
            try next.advanceRevision()
            next.tasks.removeAll { $0.id == task.id }; next.history.removeValue(forKey: task.id.uuidString)
            next.executionHistory.removeValue(forKey: task.id.uuidString)
            try commit(next)
            RemoteSync.rememberDeletion("task/" + task.id.uuidString)
            try? discardDraft(task.id.uuidString)
            do { try removeConversation(task.id); RemoteSync.rememberDeletion("chat/" + task.id.uuidString) } catch {}
        } catch { errorMessage = error.localizedDescription }
    }

    func saveDraft(_ draft: TaskDraft, keepForModelSelection: Bool = false, clearingConversation: Bool = false) throws {
        guard writable else { throw TaskFailure("数据暂不可写，请保留本页内容") }
        var value = draft; value.updatedAt = Date()
        if value.base != nil { try saveConversation(value, for: value.task.id, allowEmpty: clearingConversation) }
        if !value.hasPendingEdits && !keepForModelSelection { try discardDraft(value.key); return }
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent("draft-\(value.key).json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func loadDraft(_ key: String) -> TaskDraft? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("draft-\(key).json")),
              let draft = try? JSONDecoder().decode(TaskDraft.self, from: data), Date().timeIntervalSince(draft.updatedAt) <= 7 * 86_400 else { return nil }
        return draft
    }
    func discardDraft(_ key: String) throws {
        if let draft = loadDraft(key) {
            for clip in draft.audioClips { removeAudio(clip) }
        }
        let url = directory.appendingPathComponent("draft-\(key).json")
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
    func imageURL(_ image: TaskImage) -> URL { directory.appendingPathComponent(image.filename) }
    func storeImage(_ data: Data) throws -> TaskImage {
        let image = TaskImage(filename: "image-\(UUID()).jpg")
        try data.write(to: imageURL(image), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]); return image
    }
    func removeImage(_ image: TaskImage) { try? FileManager.default.removeItem(at: imageURL(image)) }
    func audioURL(_ audio: TaskAudio) -> URL { directory.appendingPathComponent(audio.filename) }
    func removeAudio(_ audio: TaskAudio) { try? FileManager.default.removeItem(at: audioURL(audio)) }
    func conversation(_ id: UUID) throws -> TaskConversation? {
        try TaskConversationArchive(directory: directory).load(id)
    }
    func dailyConversation(_ day: String) throws -> TaskDailyConversation? {
        try TaskDailyConversationArchive(directory: directory).load(day)
    }
    func saveDailyConversation(_ value: TaskDailyConversation) throws {
        try TaskDailyConversationArchive(directory: directory).save(value)
        NotificationCenter.default.post(name: .venusLibraryChanged, object: nil)
    }
    func dailyConversations() throws -> [TaskDailyConversation] {
        try TaskDailyConversationArchive(directory: directory).list()
    }
    func deleteDailyConversation(_ day: String) throws {
        try TaskDailyConversationArchive(directory: directory).remove(day)
        RemoteSync.rememberDeletion("daily/" + day)
        clearExpiredDrafts()
        NotificationCenter.default.post(name: .venusLibraryChanged, object: nil)
    }
    private func saveConversation(_ draft: TaskDraft, for taskID: UUID, allowEmpty: Bool = false) throws {
        guard allowEmpty || !draft.messages.isEmpty else { return }
        let old = try conversation(taskID)
        let originID = draft.task.id == taskID ? draft.conversationID : nil
        let value = TaskConversation(id: old?.id ?? originID ?? UUID(), taskID: taskID, messages: draft.messages)
        try TaskConversationArchive(directory: directory).save(value)
        NotificationCenter.default.post(name: .venusLibraryChanged, object: nil)
    }
    private func removeConversation(_ id: UUID) throws {
        try TaskConversationArchive(directory: directory).remove(id)
    }
    private func clearExpiredDrafts() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        var referenced = Set<String>()
        var allImageReferencesReadable = true
        for file in files where file.lastPathComponent.hasPrefix("daily-conversation-") && file.pathExtension == "json" {
            guard let conversation = try? JSONDecoder().decode(TaskDailyConversation.self, from: Data(contentsOf: file)) else {
                allImageReferencesReadable = false
                continue
            }
            for message in conversation.messages { referenced.formUnion((message.images ?? []).map(\.filename)) }
        }
        for file in files where file.lastPathComponent.hasPrefix("conversation-") && file.pathExtension == "json" {
            guard let conversation = try? JSONDecoder().decode(TaskConversation.self, from: Data(contentsOf: file)) else {
                allImageReferencesReadable = false
                continue
            }
            for message in conversation.messages { referenced.formUnion((message.images ?? []).map(\.filename)) }
        }
        for file in files where file.lastPathComponent.hasPrefix("draft-") {
            guard let draft = try? JSONDecoder().decode(TaskDraft.self, from: Data(contentsOf: file)) else {
                allImageReferencesReadable = false
                continue
            }
            if Date().timeIntervalSince(draft.updatedAt) > 7 * 86_400 {
                for clip in draft.audioClips { removeAudio(clip) }
                try? FileManager.default.removeItem(at: file)
            } else {
                referenced.formUnion(draft.images.map(\.filename))
                referenced.formUnion(draft.audioClips.map(\.filename))
                for message in draft.messages { referenced.formUnion((message.images ?? []).map(\.filename)) }
            }
        }
        for file in files where !referenced.contains(file.lastPathComponent) {
            let name = file.lastPathComponent
            if name.hasPrefix("audio-") || (allImageReferencesReadable && name.hasPrefix("image-")) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func refreshNotifications(requestPermission: Bool = false) {
        guard hasLoadedTasks else { return }
        let tasks = database.tasks
        let history = database.executionHistory
        Task { let message = await notifications.reconcile(tasks, history: history, requestPermission: requestPermission)
            await MainActor.run { self.notificationMessage = message }
        }
    }

    func retryDelivery() { publishSnapshot(); refreshNotifications(requestPermission: true) }

    func updateWatchRecordingTargets(_ targets: [WatchRecordingTarget]) {
        let latest = Array(targets.prefix(40))
        guard latest != watchRecordingTargets else { return }
        watchRecordingTargets = latest
        publishSnapshot()
    }

    private func snapshot() -> TaskSnapshot {
        TaskRules.watchSnapshot(reminders, revision: database.revision)
    }
    private func snapshotContext() -> [String: Any] {
        var context: [String: Any] = [:]
        if let targets = try? JSONEncoder().encode(watchRecordingTargets) { context["recordingTargets"] = targets }
        guard hasLoadedTasks, let data = try? JSONEncoder().encode(snapshot()) else { return context }
        if data.count > 30_000 {
            queueSnapshotFile(data)
            context["snapshotPendingRevision"] = database.revision
        } else {
            context["taskSnapshot"] = data
        }
        return context
    }
    private func queueSnapshotFile(_ data: Data) {
        guard session.activationState == .activated else { return }
        let transfers = session.outstandingFileTransfers.filter { $0.file.metadata?["kind"] as? String == "taskSnapshot" }
        if transfers.contains(where: { $0.file.metadata?["revision"] as? Int == database.revision }) { return }
        for transfer in transfers { transfer.cancel() }
        do {
            let url = directory.appendingPathComponent("watch-snapshot-\(UUID()).json")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            session.transferFile(url, metadata: ["kind": "taskSnapshot", "revision": database.revision])
        } catch { syncMessage = "大列表同步未开始，请重试：\(error.localizedDescription)" }
    }
    private func publishSnapshot() {
        guard WCSession.isSupported(), session.activationState == .activated else { return }
        guard session.isPaired else { syncMessage = "已保存 · 等待配对手表"; return }
        guard session.isWatchAppInstalled else { syncMessage = "已保存 · 手表任务应用尚未安装"; return }
        do {
            try session.updateApplicationContext(snapshotContext())
            syncMessage = hasLoadedTasks ? "已保存 · 等待手表接收" : "任务暂不可读 · 手表保留上次同步结果"
        }
        catch { syncMessage = "已保存 · 手表同步待重试" }
    }
    private func receive(_ context: [String: Any]) -> [String: Any] {
        guard let data = context["completionOperation"] as? Data,
              let operation = try? JSONDecoder().decode(CompletionOperation.self, from: data) else { return snapshotContext() }
        var ack: CompletionAck
        if let previous = database.acknowledgements[operation.id.uuidString] { ack = previous }
        else {
            var next = database
            let index = next.tasks.firstIndex { $0.id == operation.taskID }
            let accepted = index.map { TaskRules.accepts(operation, for: next.tasks[$0]) } ?? false
            ack = CompletionAck(operationID: operation.id, accepted: accepted)
            if accepted, let index {
                let now = Date()
                let completesCycle = operation.isDone && !next.tasks[index].isDone && next.tasks[index].schedule.recurrence != .once
                var completed = next.tasks[index]
                if completed.isDone != operation.isDone {
                    completed.isDone = operation.isDone
                    completed.completedAt = operation.isDone ? now : nil
                    if !operation.isDone { completed.notificationVersion = UUID() }
                }
                var updated = completed
                if completesCycle {
                    do { updated = try TaskRules.nextCycle(afterCompleting: completed, now: now) }
                    catch { errorMessage = error.localizedDescription; return snapshotContext() }
                }
                do { try next.advanceRevision() }
                catch { errorMessage = error.localizedDescription; return snapshotContext() }
                updated.revision = next.revision
                updated.fieldVersions[TaskField.isDone.rawValue] = next.revision
                if completesCycle { updated.fieldVersions[TaskField.schedule.rawValue] = next.revision }
                var executions = next.executionHistory[operation.taskID.uuidString] ?? []
                TaskExecutionHistory.capture(previous: next.tasks[index], current: updated,
                                             completedCycle: completesCycle ? completed : nil,
                                             at: now, source: "Apple Watch", into: &executions)
                next.executionHistory[operation.taskID.uuidString] = executions
                next.tasks[index] = updated
                ack.completionRevision = next.revision
                var history = next.history[operation.taskID.uuidString] ?? []
                if completesCycle {
                    completed.revision = next.revision
                    completed.fieldVersions = updated.fieldVersions
                    history.insert(TaskVersion(source: "Apple Watch 完成本次周期", task: completed), at: 0)
                }
                history.insert(TaskVersion(source: completesCycle ? "自动安排下一次" : "Apple Watch", task: updated), at: 0)
                next.history[operation.taskID.uuidString] = Array(history.prefix(20))
            }
            next.acknowledgements[operation.id.uuidString] = ack
            if next.acknowledgements.count > 512 { next.acknowledgements = [operation.id.uuidString: ack] }
            do { try commit(next) } catch { errorMessage = error.localizedDescription; return snapshotContext() }
        }
        var reply = snapshotContext(); reply["completionAck"] = try? JSONEncoder().encode(ack)
        if let task = snapshot().tasks.first(where: { $0.id == operation.taskID }) {
            reply["completionTask"] = try? JSONEncoder().encode(task)
        }
        return reply
    }
    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        DispatchQueue.main.async { self.publishSnapshot() }
    }
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        DispatchQueue.main.async { replyHandler(self.receive(message)) }
    }
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        DispatchQueue.main.async {
            let reply = self.receive(userInfo)
            if session.activationState == .activated { session.transferUserInfo(reply) }
        }
    }
    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard file.metadata?["kind"] as? String == "watchRecording",
              let rawID = file.metadata?["id"] as? String, let id = UUID(uuidString: rawID) else { return }
        do {
            try RecordingStorage.prepare()
            let fileName = "\(id.uuidString).m4a"
            let audioURL = RecordingStorage.incomingDirectory.appendingPathComponent(fileName)
            if !FileManager.default.fileExists(atPath: audioURL.path) {
                try FileManager.default.copyItem(at: file.fileURL, to: audioURL)
            }
            let timestamp = (file.metadata?["createdAt"] as? NSNumber)?.doubleValue
            let createdAt = timestamp.flatMap { value -> Date? in
                guard (Date.distantPast.timeIntervalSince1970...Date.distantFuture.timeIntervalSince1970).contains(value) else { return nil }
                return Date(timeIntervalSince1970: value)
            } ?? .now
            let reportedDuration = (file.metadata?["duration"] as? NSNumber)?.doubleValue ?? 0
            let duration = reportedDuration.isFinite ? max(0, reportedDuration) : 0
            let title = (file.metadata?["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? "手表录音 · \(createdAt.formatted(date: .abbreviated, time: .shortened))"
            let supplementForID = (file.metadata?["supplementForID"] as? String).flatMap(UUID.init(uuidString:))
            let recording = VoiceRecording(id: id, title: title, createdAt: createdAt, duration: duration,
                                           audioFileName: fileName, transcript: "", summary: "", origin: .appleWatch,
                                           supplementForID: supplementForID)
            let metadataURL = RecordingStorage.incomingDirectory.appendingPathComponent("\(id.uuidString).json")
            try JSONEncoder().encode(recording).write(to: metadataURL, options: [.atomic])
            DispatchQueue.main.async { NotificationCenter.default.post(name: .watchRecordingArrived, object: id) }
        } catch {
            DispatchQueue.main.async { self.errorMessage = "手表录音未能导入：\(error.localizedDescription)" }
        }
    }
    func sessionReachabilityDidChange(_ session: WCSession) { DispatchQueue.main.async { self.publishSnapshot() } }
    func sessionWatchStateDidChange(_ session: WCSession) { DispatchQueue.main.async { self.publishSnapshot() } }
    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard fileTransfer.file.metadata?["kind"] as? String == "taskSnapshot" else { return }
        try? FileManager.default.removeItem(at: fileTransfer.file.fileURL)
        if error != nil { DispatchQueue.main.async { self.syncMessage = "大列表同步待重试" } }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        DispatchQueue.main.async {
            if info["kind"] as? String == TaskNotifications.summaryKind {
                self.notificationSummaryRequested = true
            } else {
                self.notificationTaskID = (info["taskID"] as? String).flatMap(UUID.init(uuidString:))
            }
            completionHandler()
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) { completionHandler([.banner, .sound]) }
}
