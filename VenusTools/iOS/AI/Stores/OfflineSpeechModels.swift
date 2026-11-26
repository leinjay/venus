import Foundation
import Combine
import CryptoKit

import Combine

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
