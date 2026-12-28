import Foundation

@MainActor
enum PerspectiveDomestic {
    static func speech(text: String, voice: String, rate: Double, api: RemoteAPI, owner: RemoteProfile) async throws -> Data {
        try Task.checkCancellation()
        let auth = try ModelRegistry.shared.aliyunCredentials()
        guard ModelRegistry.shared.managerAPI?.cookie == api.cookie,
              AtlasRoutingSettings.boundAccount == owner.accountId,
              auth.baseURL.host == "dashscope.aliyuncs.com" else { throw RemoteFailure.wrongOwner }
        let result = try await perform(text: text, voice: voice, rate: rate, key: auth.key)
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

    private static func perform(text: String, voice: String, rate: Double, key: String) async throws -> Data {
        guard !text.isEmpty, text.utf16.count <= 512, voice.utf8.count <= 150,
              voice.wholeMatch(of: #/aliyun:(flash|plus):[A-Za-z0-9._-]+/#) != nil,
              (0.5...2.0).contains(rate) else { throw RemoteFailure.invalid }
        let parts = voice.components(separatedBy: ":")
        let body: [String: Any] = ["model": "qwen-audio-3.1-tts-" + parts[1],
            "input": ["voice": parts[2], "text": text, "format": "mp3", "sample_rate": 44100, "rate": rate] as [String: Any]]
        var request = URLRequest(url: URL(string: "https://dashscope.aliyuncs.com/api/v1/services/audio/tts/SpeechSynthesizer")!)
        request.timeoutInterval = 50
        request.httpMethod = "POST"
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("enable", forHTTPHeaderField: "X-DashScope-SSE")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        guard (request.httpBody?.count ?? 0) <= 512 * 1024 else { throw RemoteFailure.invalid }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url == request.url, data.count <= 12 * 1024 * 1024 else { throw RemoteFailure.unavailable }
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
        return audio
    }
}
