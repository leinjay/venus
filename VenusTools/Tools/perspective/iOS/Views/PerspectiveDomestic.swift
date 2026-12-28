import Foundation

@MainActor
enum PerspectiveDomestic {
    static func send(_ action: String, _ payload: [String: Any], api: RemoteAPI, owner: RemoteProfile) async throws -> String {
        try Task.checkCancellation()
        let auth = try ModelRegistry.shared.aliyunCredentials()
        guard ModelRegistry.shared.managerAPI?.cookie == api.cookie,
              AtlasRoutingSettings.boundAccount == owner.accountId,
              auth.baseURL.host == "dashscope.aliyuncs.com" else { throw RemoteFailure.wrongOwner }
        let result = try await perform(action, payload, key: auth.key)
        try Task.checkCancellation()
        guard ModelRegistry.shared.managerAPI?.cookie == api.cookie else { throw RemoteFailure.expired }
        return result
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 260
        return URLSession(configuration: config, delegate: RemoteRedirectGuard(), delegateQueue: nil)
    }()

    private static func perform(_ action: String, _ payload: [String: Any], key: String) async throws -> String {
        let body: [String: Any]
        let path: String
        switch action {
        case "speech":
            guard let text = payload["text"] as? String, !text.isEmpty, text.utf16.count <= 512,
                  let voice = payload["voice"] as? String, voice.utf8.count <= 150,
                  voice.wholeMatch(of: #/aliyun:(flash|plus):[A-Za-z0-9._-]+/#) != nil,
                  let rate = payload["rate"] as? Double, (0.5...2.0).contains(rate) else { throw RemoteFailure.invalid }
            let parts = voice.components(separatedBy: ":")
            path = "/api/v1/services/audio/tts/SpeechSynthesizer"
            body = ["model": "qwen-audio-3.1-tts-" + parts[1],
                    "input": ["voice": parts[2], "text": text, "format": "mp3", "sample_rate": 44100, "rate": rate] as [String: Any]]
        case "assistant":
            guard let model = payload["model"] as? String,
                  model.wholeMatch(of: #/qwen[\w.-]{1,60}/#) != nil,
                  let input = payload["input"] as? [[String: String]], (1...25).contains(input.count),
                  input.allSatisfy({ ["user", "assistant"].contains($0["role"] ?? "") && $0.count == 2 && $0["content"] != nil }),
                  let instructions = payload["instructions"] as? String,
                  let effort = payload["effort"] as? String, ["none","low","medium","high","xhigh"].contains(effort),
                  let search = payload["search"] as? Bool else { throw RemoteFailure.invalid }
            path = "/compatible-mode/v1/responses"
            var options: [String: Any] = ["model": model, "input": input, "store": false,
                "instructions": instructions + (search ? "\n可联网查找公开资料并标明来源，搜索词不包含私人信息。" : "\n本次不使用联网搜索。"),
                "reasoning": ["effort": effort], "max_output_tokens": effort == "xhigh" ? 24000 : effort == "high" ? 16000 : 9600]
            if search {
                options["tools"] = [["type": "web_search"]]
                options["include"] = ["web_search_call.action.sources"]
            }
            body = options
        default: throw RemoteFailure.invalid
        }
        var request = URLRequest(url: URL(string: "https://dashscope.aliyuncs.com" + path)!)
        request.timeoutInterval = action == "speech" ? 50 : 240
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if action == "speech" { request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard (request.httpBody?.count ?? 0) <= 512 * 1024 else { throw RemoteFailure.invalid }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url, data.count <= 12 * 1024 * 1024 else { throw RemoteFailure.unavailable }
        if action == "assistant" {
            guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  !["failed", "incomplete"].contains(result["status"] as? String ?? ""),
                  let output = result["output"] as? [[String: Any]] else { throw RemoteFailure.invalid }
            let visible = output.filter { ["message", "web_search_call"].contains($0["type"] as? String ?? "") }
            let reply = try JSONSerialization.data(withJSONObject: ["output": visible])
            guard reply.count < 192 * 1024 else { throw RemoteFailure.invalid }
            return String(decoding: reply, as: UTF8.self)
        }
        guard http.mimeType == "text/event-stream" else { throw RemoteFailure.invalid }
        var audio = Data()
        var complete = false
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("data:") {
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if json.isEmpty || json == "[DONE]" { continue }
            guard let event = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  event["code"] == nil, let output = event["output"] as? [String: Any] else { throw RemoteFailure.invalid }
            if output["finish_reason"] as? String == "stop" { complete = true }
            if let part = output["audio"] as? [String: Any], let bytes = part["data"] as? String {
                guard let decoded = Data(base64Encoded: bytes) else { throw RemoteFailure.invalid }
                audio.append(decoded)
            }
        }
        guard complete, audio.count >= 300, audio.starts(with: "ID3".utf8) ||
              (audio[0] == 255 && (audio[1] & 224) == 224) else { throw RemoteFailure.invalid }
        return audio.base64EncodedString()
    }
}
