import AVFoundation
import Foundation

enum RecordingCloudStage: Equatable {
    case preparing, uploading(Int), submitting, queued, recognizing, downloading, saving

    var title: String {
        switch self {
        case .preparing: "准备录音"
        case .uploading: "上传音频"
        case .submitting: "提交转写"
        case .queued: "云端排队"
        case .recognizing: "识别人声与文字"
        case .downloading: "获取转写结果"
        case .saving: "整理并保存转写"
        }
    }

    var order: Int {
        switch self {
        case .preparing: 0
        case .uploading: 1
        case .submitting: 2
        case .queued: 3
        case .recognizing: 4
        case .downloading: 5
        case .saving: 6
        }
    }

    var uploadProgress: Double? {
        guard case .uploading(let percent) = self, percent >= 0 else { return nil }
        return Double(percent) / 100
    }
}

struct AliyunRecordingTranscription {
    static let model = "qwen-audio-3.1-asr-flash-filetrans"
    static let shortModel = "qwen-audio-3.1-asr-flash"

    struct Result: Decodable {
        struct Track: Decodable {
            struct Word: Decodable {
                let beginTime: Int
                let endTime: Int
                let text: String
                let punctuation: String?
            }

            struct Sentence: Decodable {
                let beginTime: Int
                let endTime: Int
                let text: String
                let speakerId: Int?
                let words: [Word]?
            }

            let text: String?
            let transcript: String?
            let sentences: [Sentence]?
        }

        var transcripts: [Track]

        func transcript(layout: SpeakerSampleFusion.Layout, existingSpeakerIDs: Set<Int> = []) throws
            -> (text: String, lines: [RecordingTranscriptLine]) {
            let track = transcripts.first
            let sentences = (track?.sentences ?? []).compactMap { sentence -> SpeakerSampleFusion.Sentence? in
                let text = sentence.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let start = max(0, Double(sentence.beginTime) / 1_000)
                let end = max(start, Double(sentence.endTime) / 1_000)
                let id = sentence.speakerId.flatMap { $0 >= 0 ? $0 : nil }
                let line = RecordingTranscriptLine(start: start, end: end, speakerID: id, text: text)
                let words = (sentence.words ?? []).map {
                    SpeakerSampleFusion.Word(start: Double($0.beginTime) / 1_000, end: Double($0.endTime) / 1_000,
                                             text: $0.text + ($0.punctuation ?? ""))
                }
                return SpeakerSampleFusion.Sentence(line: line, words: words)
            }
            let text = (track?.transcript ?? track?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !layout.references.isEmpty && sentences.isEmpty && !text.isEmpty {
                throw ModelFailure("百炼未返回时间戳，无法从补录结果中移除人声样本。")
            }
            let lines = SpeakerSampleFusion.fuse(sentences, layout: layout, existingSpeakerIDs: existingSpeakerIDs)
            return (layout.references.isEmpty && !text.isEmpty ? text : lines.map(\.text).joined(separator: "\n"), lines)
        }
    }

    struct ExpiredJob: LocalizedError {
        var errorDescription: String? { "云端任务已过期，请重新转写。" }
    }

    struct FailedJob: LocalizedError {
        let code: String
        var errorDescription: String? { "百炼未能完成转写（\(code)），可以重新转写。" }
    }

    private struct Policy: Decodable {
        let policy: String
        let signature: String
        let uploadDir: String
        let uploadHost: URL
        let ossAccessKeyId: String
        let xOssObjectAcl: String
        let xOssForbidOverwrite: String
        let maxFileSizeMb: Int64?

        enum CodingKeys: String, CodingKey {
            case policy, signature, uploadDir, uploadHost, ossAccessKeyId, xOssObjectAcl, xOssForbidOverwrite, maxFileSizeMb
        }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            policy = try fields.decode(String.self, forKey: .policy)
            signature = try fields.decode(String.self, forKey: .signature)
            uploadDir = try fields.decode(String.self, forKey: .uploadDir)
            uploadHost = try fields.decode(URL.self, forKey: .uploadHost)
            ossAccessKeyId = try fields.decode(String.self, forKey: .ossAccessKeyId)
            xOssObjectAcl = try fields.decode(String.self, forKey: .xOssObjectAcl)
            xOssForbidOverwrite = try fields.decode(String.self, forKey: .xOssForbidOverwrite)
            maxFileSizeMb = (try? fields.decode(Int64.self, forKey: .maxFileSizeMb))
                ?? (try? fields.decode(String.self, forKey: .maxFileSizeMb)).flatMap(Int64.init)
        }
    }

    private struct Envelope<T: Decodable>: Decodable { let output: T }
    private struct UploadPolicy: Decodable { let data: Policy }
    private struct ServiceError: Decodable { var code: String? }
    private struct TaskOutput: Decodable {
        struct FileResult: Decodable {
            var subtaskStatus: String
            var transcriptionUrl: URL?
            var code: String?
        }
        var taskId: String?
        var taskStatus: String
        var code: String?
        var results: [FileResult]?
    }
    private struct ShortOutput: Decodable { var text: String }

    private let base: URL
    private let key: String
    private let credentialID: UUID
    private let session: URLSession
    private let allowedModels: [String]

    @MainActor init() throws {
        allowedModels = ModelRegistry.shared.allowedTranscriptionModels
        let credentials = try ModelRegistry.shared.aliyunCredentials()
        base = credentials.baseURL.deletingLastPathComponent().deletingLastPathComponent().appending(path: "api/v1")
        key = credentials.key
        credentialID = credentials.id
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 600
        configuration.httpShouldSetCookies = false
        session = URLSession(configuration: configuration, delegate: NoModelRedirect(), delegateQueue: nil)
    }

    func close() { session.finishTasksAndInvalidate() }

    // A long transcription can span a key change while preparing audio or polling the cloud job.
    @MainActor private func checkAccount() throws {
        try Task.checkCancellation()
        guard ModelRegistry.shared.aliyunCredentialID == credentialID else {
            throw ModelFailure("阿里云密钥已更改，请重新转写。")
        }
    }

    func submit(audio: URL, stage: @escaping @Sendable (RecordingCloudStage) -> Void) async throws -> String {
        guard allowedModels.contains(Self.model) else { throw ModelFailure("当前账号未启用录音转写模型") }
        stage(.uploading(-1))
        var components = URLComponents(url: base.appending(path: "uploads"), resolvingAgainstBaseURL: false)
        components?.queryItems = [.init(name: "action", value: "getPolicy"), .init(name: "model", value: Self.model)]
        guard let policyURL = components?.url else { throw ModelFailure("无法准备上传地址。") }
        let policy = try decode(UploadPolicy.self, from: await data(for: authorized(policyURL))).data
        let cloudURL = try await upload(audio, policy: policy, stage: stage)
        try Task.checkCancellation()

        stage(.submitting)
        var request = try jsonRequest("services/audio/asr/transcription", body: [
            "model": Self.model,
            "input": ["file_urls": [cloudURL]],
            "parameters": ["channel_id": [0], "diarization_enabled": true]
        ])
        request.setValue("enable", forHTTPHeaderField: "X-DashScope-Async")
        request.setValue("enable", forHTTPHeaderField: "X-DashScope-OssResourceResolve")
        let output = try decode(Envelope<TaskOutput>.self, from: await data(for: request)).output
        guard let id = output.taskId, !id.isEmpty else { throw ModelFailure("百炼未返回转写任务编号。") }
        return id
    }

    func result(for id: String, submittedAt: Date, stage: @escaping @Sendable (RecordingCloudStage) -> Void) async throws -> Result {
        let deadline = Date().addingTimeInterval(3_600)
        var transientFailures = 0
        while Date() < deadline {
            try Task.checkCancellation()
            guard Date().timeIntervalSince(submittedAt) < 86_400 else { throw ExpiredJob() }
            let output: TaskOutput
            do {
                let request = authorized(base.appending(path: "tasks").appendingPathComponent(id))
                output = try decode(Envelope<TaskOutput>.self, from: await data(for: request)).output
                transientFailures = 0
            } catch let error as URLError where error.code != .cancelled && transientFailures < 3 {
                transientFailures += 1
                try await Task.sleep(for: .seconds(5 * transientFailures))
                continue
            }
            switch output.taskStatus {
            case "PENDING":
                stage(.queued)
            case "RUNNING":
                stage(.recognizing)
            case "SUCCEEDED":
                guard let file = output.results?.first, file.subtaskStatus == "SUCCEEDED",
                      let link = file.transcriptionUrl, link.scheme == "https",
                      link.user == nil, link.password == nil else {
                    throw FailedJob(code: output.results?.first?.code ?? "MissingResult")
                }
                stage(.downloading)
                return try decode(Result.self, from: await data(for: URLRequest(url: link)))
            case "UNKNOWN":
                throw ExpiredJob()
            default:
                throw FailedJob(code: output.code ?? output.taskStatus)
            }
            let delay = Date().timeIntervalSince(submittedAt) < 60 ? 3 : 10
            try await Task.sleep(for: .seconds(delay))
        }
        throw ModelFailure("云端转写仍在处理，请稍后继续查询。")
    }

    func transcribeShortAudio(_ audio: URL) async throws -> String {
        guard allowedModels.contains(Self.shortModel) else { throw ModelFailure("当前账号未启用语音转文字模型") }
        let size = try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...20_000_000).contains(size) else { throw ModelFailure("音频为空或超过 20 MB，请录制较短的内容。") }
        let format = audio.pathExtension.lowercased() == "wav" ? "wav" : "m4a"
        let encoded = try Data(contentsOf: audio).base64EncodedString()
        var request = try jsonRequest("services/aigc/multimodal-generation/generation", body: [
            "model": Self.shortModel,
            "input": ["messages": [[
                "role": "user",
                "content": [["type": "input_audio", "input_audio": ["data": "data:audio/\(format);base64,\(encoded)"]]]
            ]]],
            "parameters": ["format": format]
        ])
        request.setValue("disable", forHTTPHeaderField: "X-DashScope-SSE")
        return try decode(Envelope<ShortOutput>.self, from: await data(for: request)).output.text
    }

    private func upload(_ audio: URL, policy: Policy, stage: @escaping @Sendable (RecordingCloudStage) -> Void) async throws -> String {
        guard policy.uploadHost.scheme == "https", policy.uploadHost.host?.hasSuffix(".aliyuncs.com") == true,
              policy.uploadHost.user == nil, policy.uploadHost.password == nil else {
            throw ModelFailure("百炼返回的上传地址无效。")
        }
        let size = Int64(try audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        if let limit = policy.maxFileSizeMb, limit > 0, limit <= 2_048, size > limit * 1_048_576 {
            throw ModelFailure("录音超过百炼临时存储的 \(limit) MB 上传限制。")
        }
        let name = audio.lastPathComponent
        let object = policy.uploadDir + "/" + name
        let boundary = UUID().uuidString
        let fields = [
            ("OSSAccessKeyId", policy.ossAccessKeyId),
            ("policy", policy.policy),
            ("Signature", policy.signature),
            ("key", object),
            ("x-oss-object-acl", policy.xOssObjectAcl),
            ("x-oss-forbid-overwrite", policy.xOssForbidOverwrite),
            ("success_action_status", "200")
        ]
        let body = audio.deletingLastPathComponent().appending(path: "upload.multipart")
        defer { try? FileManager.default.removeItem(at: body) }
        try Data().write(to: body, options: .completeFileProtectionUntilFirstUserAuthentication)
        let destination = try FileHandle(forWritingTo: body)
        defer { try? destination.close() }
        for (key, value) in fields {
            try destination.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        try destination.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        let source = try FileHandle(forReadingFrom: audio)
        defer { try? source.close() }
        while let bytes = try source.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            try destination.write(contentsOf: bytes)
        }
        try destination.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
        try destination.synchronize()

        var request = URLRequest(url: policy.uploadHost)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let progress = UploadProgress(stage: stage)
        try await checkAccount()
        let (responseData, response) = try await session.upload(for: request, fromFile: body, delegate: progress)
        try await checkAccount()
        try validate(response, data: responseData, action: "上传录音")
        return "oss://" + object
    }

    private final class UploadProgress: NSObject, URLSessionTaskDelegate {
        let stage: @Sendable (RecordingCloudStage) -> Void

        init(stage: @escaping @Sendable (RecordingCloudStage) -> Void) { self.stage = stage }

        func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                        totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
            guard totalBytesExpectedToSend > 0 else { return }
            let fraction = min(1, max(0, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
            stage(.uploading(Int(fraction * 100)))
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private func authorized(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func jsonRequest(_ path: String, body: [String: Any]) throws -> URLRequest {
        var request = authorized(base.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func data(for request: URLRequest) async throws -> Data {
        try await checkAccount()
        let (data, response) = try await session.data(for: request)
        try await checkAccount()
        try validate(response, data: data, action: "百炼语音请求")
        return data
    }

    private func validate(_ response: URLResponse, data: Data, action: String) throws {
        guard let http = response as? HTTPURLResponse else { throw ModelFailure("语音服务响应无效。") }
        guard (200..<300).contains(http.statusCode) else {
            let code = (try? JSONDecoder().decode(ServiceError.self, from: data))?.code
            let detail = code.flatMap { $0.range(of: "^[A-Za-z0-9._-]{1,80}$", options: .regularExpression) == nil ? nil : $0 }
            throw ModelFailure("\(action)失败（HTTP \(http.statusCode)\(detail.map { " · " + $0 } ?? "")）。")
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from bytes: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(type, from: bytes) }
        catch { throw ModelFailure("百炼返回的转写数据格式异常，请稍后重试。") }
    }
}
