import Foundation
import CryptoKit
import MLX
import os
import SherpaOnnx
import SherpaOnnxC

private struct SpeechModelFile {
    let path: String
    let sha256: String?
    let estimatedSize: Int64
    var downloadURL: URL? = nil
}

private struct SpeechModelSpec {
    let repository: String
    let revision: String
    let files: [SpeechModelFile]
    var legacyDownloadRevision: String? = nil

    func url(for file: SpeechModelFile) -> URL {
        file.downloadURL ?? URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(file.path)")!
    }
}

@MainActor
final class OfflineSpeechModels: ObservableObject {
    static let shared = OfflineSpeechModels()
    @Published private(set) var progress: [String: Double] = [:]
    @Published private(set) var speed: [String: Double] = [:]
    @Published private(set) var downloadStatus: [String: String] = [:]
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var revision = 0
    private var active: Set<String> = []

    private init() {
        let legacyQwenID = "sherpa-onnx/qwen3-asr-0.6b-int8"
        let savedPending = UserDefaults.standard.stringArray(forKey: "models.speech.pending") ?? []
        let pending = savedPending.filter { $0 != legacyQwenID }
        if pending != savedPending { UserDefaults.standard.set(pending, forKey: "models.speech.pending") }
        Task { for id in pending { await self.download(id) } }
    }

    private let specs: [String: SpeechModelSpec] = [
        ModelConfiguration.senseVoiceID: SpeechModelSpec(
            repository: "chris-cao/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17",
            revision: "20dc3ebe15651c2e26d7e07b04fcd84a39c3b920",
            files: [
                SpeechModelFile(path: "model.int8.onnx", sha256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51", estimatedSize: 239_000_000),
                SpeechModelFile(path: "tokens.txt", sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc", estimatedSize: 315_894)
            ]),
        ModelConfiguration.qwenASRID: SpeechModelSpec(
            repository: "zengshuishui/Qwen3-ASR-onnx",
            revision: "1.7b-int8-cb045ad80b8970c9d411d463e5b78991a566596c-c69fb1666ccb59a82c09840c511a6c894e6a2482",
            files: [
                SpeechModelFile(path: "conv_frontend.onnx", sha256: "fa894a4ba53da6a4238f2a6ca0b09362e505d39cecbd646051b033e2e8d7e2fb", estimatedSize: 48_080_441,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/cb045ad80b8970c9d411d463e5b78991a566596c/model_1.7B/conv_frontend.onnx")!),
                SpeechModelFile(path: "encoder.int8.onnx", sha256: "436fbd910a0c8914851e5ac1354e807be9f283d08a5da728adaa609731c41469", estimatedSize: 314_222_162,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/model_1.7B/encoder.int8.onnx")!),
                SpeechModelFile(path: "decoder.int8.onnx", sha256: "c43c853fa6e97d08365cb8a5502b360b595cd43c00dc60e4d8ca7cc18cad460b", estimatedSize: 2_037_458_645,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/cb045ad80b8970c9d411d463e5b78991a566596c/model_1.7B/decoder.int8.onnx")!),
                SpeechModelFile(path: "tokenizer/merges.txt", sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5", estimatedSize: 1_671_853,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/merges.txt")!),
                SpeechModelFile(path: "tokenizer/tokenizer_config.json", sha256: "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c", estimatedSize: 12_487,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/tokenizer_config.json")!),
                SpeechModelFile(path: "tokenizer/vocab.json", sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910", estimatedSize: 2_776_833,
                                downloadURL: URL(string: "https://modelscope.cn/models/zengshuishui/Qwen3-ASR-onnx/resolve/c69fb1666ccb59a82c09840c511a6c894e6a2482/tokenizer/vocab.json")!)
            ],
            legacyDownloadRevision: "1.7b-int8-cb045ad-c69fb166")
    ]

    private func directory(_ id: String) -> URL {
        let name = id == ModelConfiguration.senseVoiceID ? "SenseVoiceSmall" : "Qwen3ASR17B"
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Models/OfflineSpeech", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
    }

    private func bundledDirectory(_ id: String) -> URL? {
        guard id == ModelConfiguration.qwenASRID,
              let resources = Bundle.main.resourceURL else { return nil }
        return resources.appendingPathComponent("RecorderModels/Qwen3ASR17B", isDirectory: true)
    }

    private func installationIssue(at directory: URL, spec: SpeechModelSpec, bundled: Bool) -> String? {
        if let file = spec.files.first(where: {
            ((try? directory.appendingPathComponent($0.path).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) <= 0
        }) {
            return "缺少模型文件 \(file.path)"
        }
        guard let revision = try? String(contentsOf: directory.appendingPathComponent("verified"), encoding: .utf8) else {
            return "模型文件未完成校验"
        }
        guard revision == spec.revision || (!bundled && revision == spec.legacyDownloadRevision) else {
            return "模型文件的校验版本不匹配"
        }
        return nil
    }

    func isBundled(_ id: String) -> Bool {
        guard let spec = specs[id], let directory = bundledDirectory(id) else { return false }
        return installationIssue(at: directory, spec: spec, bundled: true) == nil
    }

    func isReady(_ id: String) -> Bool {
        guard let spec = specs[id] else { return false }
        return isBundled(id) || installationIssue(at: directory(id), spec: spec, bundled: false) == nil
    }

    func modelDirectory(_ id: String) throws -> URL {
        guard let spec = specs[id] else { throw ModelFailure("未配置该离线语音模型。") }
        let bundled = bundledDirectory(id)
        let bundledIssue = bundled.flatMap { installationIssue(at: $0, spec: spec, bundled: true) }
        if let bundled, bundledIssue == nil { return bundled }

        let downloaded = directory(id)
        let downloadedIssue = installationIssue(at: downloaded, spec: spec, bundled: false)
        if downloadedIssue == nil { return downloaded }

        if FileManager.default.fileExists(atPath: downloaded.path), let downloadedIssue {
            throw ModelFailure("已下载的离线模型不可用：\(downloadedIssue)。请在模型列表重新下载。")
        }
        if let bundledIssue {
            throw ModelFailure("内置 Qwen3-ASR 不可用：\(bundledIssue)。请在模型列表下载，或安装包含完整模型的 App。")
        }
        throw ModelFailure("离线语音模型尚未下载，请先在模型列表下载。")
    }

    func size(_ id: String) -> Int64 {
        guard let spec = specs[id] else { return 0 }
        guard isReady(id) else { return spec.files.reduce(0) { $0 + $1.estimatedSize } }
        let dir = isBundled(id) ? (bundledDirectory(id) ?? directory(id)) : directory(id)
        return spec.files.reduce(0) {
            $0 + Int64((try? dir.appendingPathComponent($1.path).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    func download(_ id: String) async {
        guard let spec = specs[id], !isReady(id), progress[id] == nil, !active.contains(id) else { return }
        var pending = UserDefaults.standard.stringArray(forKey: "models.speech.pending") ?? []
        if !pending.contains(id) { pending.append(id) }
        UserDefaults.standard.set(pending, forKey: "models.speech.pending")
        progress[id] = 0
        speed[id] = 0
        errors[id] = nil
        downloadStatus[id] = "正在连接…"
        let dir = directory(id)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let marker = dir.appendingPathComponent("verified")
            try? FileManager.default.removeItem(at: marker)
            let total = Double(spec.files.reduce(Int64(0)) { $0 + $1.estimatedSize })
            var completed: Int64 = 0
            let configuration = URLSessionConfiguration.default
            configuration.waitsForConnectivity = true
            configuration.timeoutIntervalForRequest = 120
            configuration.timeoutIntervalForResource = 3600
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let requests = spec.files.filter { !FileManager.default.fileExists(atPath: dir.appendingPathComponent($0.path).path) }.map { file in
                URLRequest(url: spec.url(for: file))
            }
            BackgroundModelTransfers.shared.enqueue(requests)
            for file in spec.files {
                try Task.checkCancellation()
                let url = spec.url(for: file)
                let dest = dir.appendingPathComponent(file.path)
                if let expected = file.sha256, FileManager.default.fileExists(atPath: dest.path),
                   try await Self.sha256(dest) == expected {
                    completed += Int64((try dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    progress[id] = min(0.99, Double(completed) / total)
                    continue
                }
                let start = completed
                let delegate = SpeechDownloadProgress { written, rate in
                    Task { @MainActor in
                        guard self.progress[id] != nil else { return }
                        self.progress[id] = min(0.99, Double(start + written) / total)
                        self.speed[id] = rate
                        self.downloadStatus[id] = rate > 0 ? "正在下载 \(file.path)" : "等待网络数据…"
                    }
                }
                var request = URLRequest(url: url)
                request.timeoutInterval = 300
                var downloaded: (URL, URLResponse)?
                var lastError: Error?
                for attempt in 0..<3 {
                    do {
                        downloaded = try await delegate.download(request, configuration: configuration)
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                        speed[id] = 0
                        if attempt < 2 { try await Task.sleep(for: .seconds(2 * (attempt + 1))) }
                    }
                }
                guard let (temporary, response) = downloaded else {
                    throw ModelFailure("下载 \(file.path) 时连接中断，已自动重试 3 次：\(lastError?.localizedDescription ?? "未知网络错误")。已校验的文件会保留，点击下载可继续。")
                }
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    throw ModelFailure("下载 \(file.path) 失败，HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)。")
                }
                let actual = (try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard actual > 0 else { throw ModelFailure("下载文件为空：\(file.path)") }
                if let expected = file.sha256 {
                    speed[id] = 0
                    downloadStatus[id] = "正在校验 \(file.path)…"
                    let hash = try await Self.sha256(temporary)
                    guard hash == expected else {
                        try? FileManager.default.removeItem(at: temporary)
                        throw ModelFailure("文件校验失败：\(file.path)，请重试。")
                    }
                }
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.moveItem(at: temporary, to: dest)
                completed += Int64(actual)
            }
            try spec.revision.write(to: marker, atomically: true, encoding: .utf8)
            revision += 1
        } catch {
            errors[id] = error.localizedDescription
        }
        let remaining = (UserDefaults.standard.stringArray(forKey: "models.speech.pending") ?? []).filter { $0 != id }
        UserDefaults.standard.set(remaining, forKey: "models.speech.pending")
        progress[id] = nil
        speed[id] = nil
        downloadStatus[id] = nil
    }

    nonisolated private static func sha256(_ url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var digest = SHA256()
            while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty { digest.update(data: block) }
            return digest.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    func remove(_ id: String) {
        guard !isBundled(id) else { return }
        guard progress[id] == nil, !active.contains(id), specs[id] != nil else {
            errors[id] = "模型正在使用或下载，请稍后再删除。"
            return
        }
        do {
            try FileManager.default.removeItem(at: directory(id))
            errors[id] = nil
            revision += 1
        } catch { errors[id] = error.localizedDescription }
    }

    func beginUse(_ id: String) throws -> URL {
        guard !active.contains(id), progress[id] == nil else { throw ModelFailure("模型正在使用或下载，请稍后重试。") }
        let dir = try modelDirectory(id)
        active.insert(id)
        return dir
    }
    func endUse(_ id: String) { active.remove(id) }
}

// Files are scheduled together so transfers continue even while Swift tasks are suspended.
final class BackgroundModelTransfers: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = BackgroundModelTransfers()
    static let identifier = "com.venus.model-downloads.v1"
    private let lock = NSRecursiveLock()
    private let root: URL
    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var waiters: [String: CheckedContinuation<(URL, URLResponse), Error>] = [:]
    private var updates: [String: @Sendable (Int64, Double) -> Void] = [:]
    private var samples: [String: (Date, Int64)] = [:]
    private var errors: [String: Error] = [:]
    private var cancelledKeys = Set<String>()
    private var timer: DispatchSourceTimer?
    private var backgroundCompletion: (() -> Void)?
    private var restoring = true
    private var restored: [() -> Void] = []

    private override init() {
        root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ModelTransfers", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.timeoutIntervalForResource = 7 * 24 * 3600
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        session.getAllTasks { values in
            self.lock.lock(); defer { self.lock.unlock() }
            for case let task as URLSessionDownloadTask in values {
                if let key = task.taskDescription { self.tasks[key] = task }
            }
            self.restoring = false
            let actions = self.restored; self.restored = []
            actions.forEach { $0() }
        }
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now(), repeating: 1)
        timer.setEventHandler { [weak self] in self?.report() }
        self.timer = timer; timer.resume()
    }
    private func key(_ url: URL) -> String {
        SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func file(_ key: String) -> URL { root.appendingPathComponent(key) }
    func enqueue(_ requests: [URLRequest]) {
        lock.lock(); defer { lock.unlock() }
        if restoring { restored.append { self.enqueue(requests) }; return }
        for request in requests {
            guard let url = request.url else { continue }
            let key = key(url)
            guard tasks[key] == nil, !FileManager.default.fileExists(atPath: file(key).path) else { continue }
            errors[key] = nil
            let task = session.downloadTask(with: request)
            task.taskDescription = key; tasks[key] = task
            task.resume()
        }
    }
    func download(_ request: URLRequest, update: @escaping @Sendable (Int64, Double) -> Void) async throws -> (URL, URLResponse) {
        guard let url = request.url else { throw ModelFailure("下载地址无效") }
        let key = key(url)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                self.attach(request, key: key, update: update, continuation: continuation)
            }
        } onCancel: {
            self.lock.lock(); defer { self.lock.unlock() }
            if self.waiters[key] == nil { self.cancelledKeys.insert(key) }
            self.tasks[key]?.cancel()
        }
    }
    private func attach(_ request: URLRequest, key: String, update: @escaping @Sendable (Int64, Double) -> Void,
                        continuation: CheckedContinuation<(URL, URLResponse), Error>) {
        lock.lock(); defer { lock.unlock() }
        if restoring {
            restored.append { self.attach(request, key: key, update: update, continuation: continuation) }; return
        }
        if cancelledKeys.remove(key) != nil { continuation.resume(throwing: CancellationError()); return }
        if let error = errors.removeValue(forKey: key) { continuation.resume(throwing: error); return }
        if FileManager.default.fileExists(atPath: file(key).path) {
            let status = Int((try? String(contentsOf: file(key + ".status"), encoding: .utf8)) ?? "200") ?? 200
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            continuation.resume(returning: (file(key), response)); return
        }
        waiters[key] = continuation; updates[key] = update
        enqueue([request])
    }
    func cancel(_ requests: [URLRequest]) {
        lock.lock(); defer { lock.unlock() }
        if restoring { restored.append { self.cancel(requests) }; return }
        for request in requests { if let url = request.url { tasks[key(url)]?.cancel() } }
    }
    private func report() {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        for (key, task) in tasks {
            let bytes = task.countOfBytesReceived
            let previous = samples[key] ?? (now, bytes)
            let rate = Double(max(0, bytes - previous.1)) / max(0.1, now.timeIntervalSince(previous.0))
            updates[key]?(bytes, rate)
            samples[key] = (now, bytes)
        }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        lock.lock(); defer { lock.unlock() }
        guard let key = downloadTask.taskDescription else { return }
        do {
            let destination = file(key)
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.moveItem(at: location, to: destination)
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else {
                try? FileManager.default.removeItem(at: destination)
                errors[key] = ModelFailure("模型下载失败，HTTP \(status)")
                return
            }
            try String(status).write(to: file(key + ".status"), atomically: true, encoding: .utf8)
        } catch { errors[key] = error }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock(); defer { lock.unlock() }
        guard let key = task.taskDescription else { return }
        tasks[key] = nil; samples[key] = nil; updates[key] = nil
        if let error { errors[key] = error }
        if waiters[key] == nil, (errors[key] as? URLError)?.code == .cancelled { errors[key] = nil }
        if let waiter = waiters.removeValue(forKey: key) {
            if let failure = errors.removeValue(forKey: key) { waiter.resume(throwing: failure) }
            else if let response = task.response { waiter.resume(returning: (file(key), response)) }
            else { waiter.resume(throwing: ModelFailure("下载没有返回文件")) }
        }
    }
    func reconnect(completion: @escaping () -> Void) {
        lock.lock(); backgroundCompletion = completion; lock.unlock()
    }
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        lock.lock(); let completion = backgroundCompletion; backgroundCompletion = nil; lock.unlock()
        DispatchQueue.main.async { completion?() }
    }
}

final class SpeechDownloadProgress: @unchecked Sendable {
    private let callback: @Sendable (Int64, Double) -> Void
    init(_ callback: @escaping @Sendable (Int64, Double) -> Void) { self.callback = callback }
    func download(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        var request = request
        request.allowsCellularAccess = configuration.allowsCellularAccess
        return try await BackgroundModelTransfers.shared.download(request, update: callback)
    }
}

enum OfflineSpeechTranscription {
    static func transcribe(_ url: URL, modelID: String, releaseMLXCache: Bool = false) async throws -> TimestampedSpeechTranscript {
        let modelName = modelID == ModelConfiguration.senseVoiceID ? "SenseVoice" : "Qwen3-ASR"
        return try await LocalModelDiagnostics.run("\(modelName) 转写") {
            try await transcribeInternal(url, modelID: modelID, modelName: modelName, releaseMLXCache: releaseMLXCache)
        }
    }

    private static func transcribeInternal(_ url: URL, modelID: String, modelName: String,
                                           releaseMLXCache: Bool) async throws -> TimestampedSpeechTranscript {
        let directory = try await OfflineSpeechModels.shared.beginUse(modelID)
        do {
            let worker = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                if releaseMLXCache { MLX.Memory.clearCache() }
                return try autoreleasepool { try recognize(url, modelID: modelID, modelName: modelName, directory: directory) }
            }
            let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            await OfflineSpeechModels.shared.endUse(modelID)
            return result
        } catch {
            await OfflineSpeechModels.shared.endUse(modelID)
            throw error
        }
    }

    private static func recognize(_ url: URL, modelID: String, modelName: String, directory: URL) throws -> TimestampedSpeechTranscript {
        let isSenseVoice = modelID == ModelConfiguration.senseVoiceID
        func memoryEvent(_ event: String) -> String {
            "\(event)（可用内存 \(os_proc_available_memory() / 1_048_576) MiB）"
        }
        LocalModelDiagnostics.record("\(modelName) 模型加载", memoryEvent("开始"))
        var config = sherpaOnnxOfflineRecognizerConfig(
            featConfig: sherpaOnnxFeatureConfig(),
            modelConfig: sherpaOnnxOfflineModelConfig(tokens: "", numThreads: 2)
        )
        let recognizer: OpaquePointer?
        if isSenseVoice {
            recognizer = directory.appendingPathComponent("model.int8.onnx").path.withCString { model in
                directory.appendingPathComponent("tokens.txt").path.withCString { tokens in
                    config.model_config.sense_voice.model = model
                    config.model_config.sense_voice.use_itn = 1
                    config.model_config.tokens = tokens
                    return SherpaOnnxCreateOfflineRecognizer(&config)
                }
            }
        } else {
            let optionsURL = FileManager.default.temporaryDirectory.appendingPathComponent("qwen3-asr-\(UUID().uuidString).conf")
            try Data("EnableCpuMemArena=0\nEnableMemPattern=0\nSessionConfig.session.disable_prepacking=1\n".utf8)
                .write(to: optionsURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: optionsURL) }
            recognizer = "cpu:\(optionsURL.path)".withCString { provider in
                config.model_config.provider = provider
                return directory.appendingPathComponent("conv_frontend.onnx").path.withCString { frontend in
                    directory.appendingPathComponent("encoder.int8.onnx").path.withCString { encoder in
                        directory.appendingPathComponent("decoder.int8.onnx").path.withCString { decoder in
                            directory.appendingPathComponent("tokenizer").path.withCString { tokenizer in
                                config.model_config.qwen3_asr.conv_frontend = frontend
                                config.model_config.qwen3_asr.encoder = encoder
                                config.model_config.qwen3_asr.decoder = decoder
                                config.model_config.qwen3_asr.tokenizer = tokenizer
                                config.model_config.qwen3_asr.max_total_len = 512
                                config.model_config.qwen3_asr.max_new_tokens = 512
                                config.model_config.qwen3_asr.temperature = 0.000001
                                config.model_config.qwen3_asr.top_p = 0.8
                                return SherpaOnnxCreateOfflineRecognizer(&config)
                            }
                        }
                    }
                }
            }
        }
        guard let recognizer else {
            let error = ModelFailure("\(modelName) 模型文件已就绪，但推理引擎初始化失败。")
            LocalModelDiagnostics.record("\(modelName) 模型加载", "失败", error: error)
            throw error
        }
        LocalModelDiagnostics.record("\(modelName) 模型加载", memoryEvent("完成"))
        defer {
            LocalModelDiagnostics.record("\(modelName) 模型释放", "开始")
            SherpaOnnxDestroyOfflineRecognizer(recognizer)
            LocalModelDiagnostics.record("\(modelName) 模型释放", "完成")
        }
        var samples: [Float] = []
        var segments: [TimestampedSpeechSegment] = []
        var offset: TimeInterval = 0
        let sampleRate = 16_000
        let chunkSize = sampleRate * (isSenseVoice ? 20 : 12)
        func decode(_ chunk: [Float]) throws {
            try Task.checkCancellation()
            if offset == 0 { LocalModelDiagnostics.record("\(modelName) 首段推理", memoryEvent("开始")) }
            guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { throw ModelFailure("无法创建语音识别任务。") }
            defer { SherpaOnnxDestroyOfflineStream(stream) }
            SherpaOnnxAcceptWaveformOffline(stream, Int32(sampleRate), chunk, Int32(chunk.count))
            SherpaOnnxDecodeOfflineStream(recognizer, stream)
            guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { throw ModelFailure("语音模型未返回结果。") }
            defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
            let text = result.pointee.text.map { String(cString: $0) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let duration = Double(chunk.count) / Double(sampleRate)
            if !text.isEmpty { segments.append(TimestampedSpeechSegment(start: offset, duration: duration, text: text)) }
            if offset == 0 { LocalModelDiagnostics.record("\(modelName) 首段推理", memoryEvent("完成")) }
            offset += duration
        }
        LocalModelDiagnostics.record("\(modelName) 读取音频并分段推理", "开始")
        try RecorderAudioSamples.read(from: url, sampleRate: sampleRate) { buffer in
            samples.append(contentsOf: buffer)
            while samples.count >= chunkSize {
                try decode(Array(samples.prefix(chunkSize)))
                samples.removeFirst(chunkSize)
            }
        }
        if !samples.isEmpty { try decode(samples) }
        LocalModelDiagnostics.record("\(modelName) 读取音频并分段推理", "完成")
        return TimestampedSpeechTranscript(text: segments.map(\.text).joined(), segments: segments)
    }
}
